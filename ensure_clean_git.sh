#!/bin/bash

set -e

echo "= Ensuring clean Git ="

cd $(git rev-parse --show-toplevel)

changed_files=$(git status --porcelain | awk '{print $2}')

if [[ -n "$changed_files" ]]; then
  echo "There are unstaged changes:"
  git status
  commit_message="Updated ${changed_files}."
  git add $changed_files
  git commit -m "$commit_message"
  git push
fi
