#!/bin/bash

# Checks the spelling of all Markdown files in the content directory using Hunspell.
#
# The language of a file is inferred from its name (e.g. index.de.md is German) or, if the name has
# no language suffix, from the language of its content directory (contentDir = "content/de"). All
# other files are assumed to be in the site's defaultContentLanguage. Region suffixes are ignored
# when choosing the dictionaries, so "de-de" is checked as "de".
#
# Words unknown to the dictionaries can be whitelisted in plain text files with one word per line
# (lines starting with '#' are comments). The following files are read, if they exist:
#   scripts_hugo/spelling/words.txt         Global, for all languages
#   scripts_hugo/spelling/words.<lang>.txt  Global, for one language
#   .spelling/words.txt                     Per repository, for all languages
#   .spelling/words.<lang>.txt              Per repository, for one language
# A word can be given an inflection model, e.g. "Kundenportal/Portal" also accepts "Kundenportals".

set -e

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
toplevel="$(git rev-parse --show-toplevel)"

# Dictionaries used per content language. English is added to other languages because technical
# texts tend to contain English terms.
declare -A dictionaries=(
    [de]="de_DE,en_GB"
    [en]="en_GB"
)

echo "= Checking spelling ="

if ! command -v hunspell > /dev/null; then
    echo "Hunspell is not installed. Run install_dependencies.sh."
    exit 1
fi

cd "$toplevel"

default_lang=$(grep -rhoP "^\s*defaultContentLanguage\s*[=:]\s*['\"]?\K[a-zA-Z_-]+" \
    config hugo.toml hugo.yaml hugo.json config.toml config.yaml config.json 2>/dev/null | head -1 || true)
default_lang=${default_lang:-en}

tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT

# Merges all exception lists relevant for a language into one personal dictionary.
build_personal_dictionary() {
    local lang="$1"
    local output="$tmp_dir/words.$lang.dic"
    : > "$output"
    for list in "$script_dir/spelling/words.txt" "$script_dir/spelling/words.$lang.txt" \
                "$toplevel/.spelling/words.txt" "$toplevel/.spelling/words.$lang.txt"; do
        if [[ -f "$list" ]]; then
            grep -vE '^\s*(#|$)' "$list" | sed 's/\s*$//' >> "$output" || true
        fi
    done
    echo "$output"
}

# Reduces Markdown to the prose to be checked, keeping the line numbers intact. Of the front matter,
# only human-readable fields are kept. Code, shortcodes, URLs, domains, HTML tags, email addresses,
# words containing digits (versions, IDs) and free-standing dashes are removed.
extract_prose() {
    awk '
        function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }

        # Front matter: keep only the values of human-readable fields.
        NR == 1 && /^(---|\+\+\+)[[:space:]]*$/ { fm_delim = trim($0); print ""; next }
        fm_delim != "" {
            if (trim($0) == fm_delim) {
                fm_delim = ""
                print ""
            } else if (match($0, /^[[:space:]]*(title|linkTitle|description|summary)[[:space:]]*[:=][[:space:]]*/)) {
                print substr($0, RSTART + RLENGTH)
            } else {
                print ""
            }
            next
        }

        # Fenced code blocks.
        fence != "" {
            if (index(trim($0), fence) == 1) fence = ""
            print ""
            next
        }
        match($0, /^[[:space:]]*(```+|~~~+)/) {
            fence = trim(substr($0, RSTART, RLENGTH))
            print ""
            next
        }

        {
            l = $0

            # HTML comments, possibly spanning several lines.
            if (in_comment) {
                i = index(l, "-->")
                if (i == 0) { print ""; next }
                l = substr(l, i + 3)
                in_comment = 0
            }
            while ((i = index(l, "<!--")) > 0) {
                rest = substr(l, i + 4)
                j = index(rest, "-->")
                if (j == 0) { l = substr(l, 1, i - 1); in_comment = 1; break }
                l = substr(l, 1, i - 1) " " substr(rest, j + 3)
            }

            gsub(/`[^`]*`/, " ", l)                                  # Inline code
            gsub(/\{\{[<%][^}]*[>%]\}\}/, " ", l)                    # Shortcodes
            if (l ~ /^[[:space:]]*\[[^]]+\]:[[:space:]]*[^[:space:]]/) l = ""  # Reference link definitions
            gsub(/\]\[[^]]*\]/, " ", l)                              # Reference link targets
            gsub(/\]\([^)]*\)/, " ", l)                              # Inline link and image targets
            gsub(/!?\[|\]/, " ", l)                                  # Remaining link brackets
            gsub(/<[^>]*>/, " ", l)                                  # HTML tags and autolinks
            gsub(/[a-zA-Z][a-zA-Z+.-]*:\/\/[^[:space:]]*/, " ", l)   # URLs
            gsub(/[^[:space:]]+@[^[:space:]]+\.[^[:space:]]+/, " ", l)  # Email addresses
            gsub(/[[:alnum:]_-]+(\.[[:alnum:]_-]+)*\.[a-z][a-z]+/, " ", l)  # Domains and file names
            gsub(/[^[:space:]]*[0-9][^[:space:]]*/, " ", l)          # Tokens with digits (versions, IDs)
            # Word-final typographic apostrophes (plural possessives like "users’") and closing single
            # quotes. Unlike the straight apostrophe, Hunspell counts "’" as part of a word.
            gsub(/’([[:space:][:punct:]]|$)/, " ", l)
            l = " " l " "
            while (gsub(/[[:space:]][-:|]+[[:space:]]/, "  ", l)) {}  # Dashes, list markers, table rules
            print l
        }
    '
}

# Prints "file:line: word (suggestions)" for every misspelled word. Uses Hunspell's pipe mode, which
# answers each input line with one result line per misspelling, followed by an empty line. Every
# line is prefixed with "^" so that Hunspell does not interpret leading characters as commands.
check_file() {
    local file="$1" dicts="$2" personal="$3"
    extract_prose < "$file" | sed 's/^/^/' \
        | hunspell -a -i utf-8 -d "$dicts" -p "$personal" \
        | awk -v file="$file" '
            NR == 1 { next }                 # Version banner
            /^$/ { line++; next }
            /^&/ {
                split($0, parts, ": ")
                n = split(parts[2], suggestions, ", ")
                s = suggestions[1]
                for (i = 2; i <= n && i <= 3; i++) s = s ", " suggestions[i]
                printf "%s:%d: %s (did you mean: %s?)\n", file, line + 1, $2, s
                next
            }
            /^#/ { printf "%s:%d: %s\n", file, line + 1, $2 }
        '
}

# Maps a Hugo language key (e.g. "de-de") to a key of the dictionaries array (e.g. "de"). Prints
# nothing if no dictionary is configured for the language.
dictionary_language() {
    local lang="${1,,}"
    if [[ -n "${dictionaries[$lang]}" ]]; then
        echo "$lang"
    elif [[ -n "${dictionaries[${lang%%[-_]*}]}" ]]; then
        echo "${lang%%[-_]*}"
    fi
}

# Lists the content directories with their language as "<dir>\t<lang>" (the language may be empty).
# Hugo can assign a language to a whole directory (e.g. contentDir = "content/de"), which shows up
# in the module mounts. Without such mounts, all of "content" is used.
content_dirs() {
    local mounts
    if command -v hugo > /dev/null && command -v jq > /dev/null \
        && mounts=$(hugo config mounts 2> /dev/null | jq -r '
            select(.owner == "") | .mounts[] | select(.target == "content")
            | [.source, (.sites.matrix.languages[0]? // .lang // "")] | @tsv') \
        && [[ -n "$mounts" ]]; then
        echo "$mounts"
    else
        printf 'content\t\n'
    fi
}

declare -A unknown_words
count=0
while IFS=$'\t' read -r dir dir_lang; do
    [[ -d "$dir" ]] || continue
    while IFS= read -r -d '' file; do
        files+=("$file")
        file_langs+=("${dir_lang:-$default_lang}")
    done < <(find "$dir" -type f -name "*.md" -print0 | sort -z)
done < <(content_dirs)

for i in "${!files[@]}"; do
    file="${files[$i]}"
    if grep -q "^draft\s*[:=]\s*true" "$file"; then
        continue
    fi
    lang=$(dictionary_language "${file_langs[$i]}")
    if [[ "$file" =~ \.([a-zA-Z_-]+)\.md$ ]] && [[ -n "$(dictionary_language "${BASH_REMATCH[1]}")" ]]; then
        lang=$(dictionary_language "${BASH_REMATCH[1]}")
    fi
    if [[ -z "$lang" ]]; then
        echo "No dictionary configured for language '${file_langs[$i]}', skipping: $file"
        continue
    fi
    personal="$tmp_dir/words.$lang.dic"
    if [[ ! -f "$personal" ]]; then
        build_personal_dictionary "$lang" > /dev/null
    fi

    findings=$(check_file "$file" "${dictionaries[$lang]}" "$personal")
    if [[ -n "$findings" ]]; then
        echo "$findings"
        while IFS= read -r finding; do
            word=$(echo "$finding" | sed -E 's/^[^:]+:[0-9]+: ([^ ]+).*/\1/; s/\.$//')
            unknown_words[$lang]+="$word"$'\n'
            count=$((count+1))
        done <<< "$findings"
    fi
done

if [ $count -gt 0 ]; then
    echo
    echo "Found $count spelling errors!"
    echo "If a word is correct, add it to .spelling/words.<lang>.txt (or .spelling/words.txt for all"
    echo "languages, or scripts_hugo/spelling/ for all repositories). Unknown words by language:"
    for lang in "${!unknown_words[@]}"; do
        echo
        echo "$lang:"
        echo -n "${unknown_words[$lang]}" | sort -u | sed 's/^/    /'
    done
    exit 1
fi
