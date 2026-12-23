# shellcheck shell=bash
# Sourced by the tasks that name age keys by their recipients, the public halves, so that no private key is printed.
# recipient_labels <recipients, one per line>: the start and end of each on one line, as a hybrid recipient has 1959
# characters.
recipient_labels() {
  local recipient labels=""
  while IFS= read -r recipient; do labels+="${labels:+, }${recipient:0:16}...${recipient: -8}"; done <<<"$1"
  printf '%s' "$labels"
}
