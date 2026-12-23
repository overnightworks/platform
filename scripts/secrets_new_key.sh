#!/usr/bin/env bash
# The command behind `mise run secrets:new-key`: makes a hybrid age key (X25519 with ML-KEM-768) and writes it into the
# file secrets:key-file prints only after the operator's copy in his password manager is proven by a paste. Beside classic
# keys it adds the new one and keeps them; a file that holds a hybrid key is kept as it is. The new file is written beside
# the old one and moved over it, so the old one is never edited. A private key passes through shell variables and pipes
# only: it is never printed, put in an argument or a child's environment, and it reaches no file but the new key file and
# wl-copy's own 0600 temporary file, whose contents end with the clear.
# Tracing would print the key and allexport would put it into every child's environment, so both end before any is made.
{ set +ax; } 2>/dev/null
set -euo pipefail
# shellcheck source=clean_up.sh
source "$(dirname "${BASH_SOURCE[0]}")/clean_up.sh"
# shellcheck source=clipboard_secret.sh
source "$(dirname "${BASH_SOURCE[0]}")/clipboard_secret.sh"
# shellcheck source=age_recipients.sh
source "$(dirname "${BASH_SOURCE[0]}")/age_recipients.sh"

fail() {
  echo "secrets:new-key: $1, nothing changed; $2" >&2
  exit 1
}

# A name the caller exported stays exported when assigned, so these are made anew.
unset new_key_text new_key pasted
new_key_text="" new_key="" pasted=""
new_file="" new_recipient="" held_recipients="" entry_saved=false
terminal_settings=""

# on_exit <status> <signal>: gives a terminal its settings back and empties the clipboard. A new file that was moved over
# the key file is what the task did, however it ends; else it goes, and the operator is told what is left to do.
on_exit() {
  # A run without the terminal would be stopped as it sets it, and the clipboard would keep the key.
  trap '' TTOU
  # Before the clipboard: a second Ctrl-C makes `mise run` return at once, and the shell takes the terminal back as it
  # then finds it.
  [ -z "$terminal_settings" ] || stty "$terminal_settings"
  release_clipboard secrets:new-key "a private key"
  if [ -n "$new_file" ] && [ ! -e "$new_file" ]; then
    echo "secrets:new-key: proven: your password manager holds a copy of the new key \
$(recipient_labels "$new_recipient"), and $key_file holds $(recipient_labels "$(age-keygen -y "$key_file")"); next, an \
agent runs mise run bootstrap:secrets"
    return
  fi
  [ -z "$new_file" ] || rm -f "$new_file"
  [ -z "$2" ] || echo "secrets:new-key: stopped by SIG$2, nothing changed; run the task again to start over" >&2
  [ "$entry_saved" = false ] || echo "secrets:new-key: the entry you just saved in your password manager is worthless, \
as nothing uses its key; delete that new one only and keep every other entry" >&2
}

key_file="$(mise run secrets:key-file)"
key_dir="$(dirname "$key_file")"
# During a drill the key every value is encrypted to sits beside its file, and a new key would replace it.
if [ -e "$key_file.drill" ] || [ -L "$key_file.drill" ]; then
  fail "$key_file.drill exists" "move it back to $key_file to end the drill"
fi
existing_ancestor="$key_dir"
until [ -e "$existing_ancestor" ] || [ -L "$existing_ancestor" ]; do
  existing_ancestor="$(dirname "$existing_ancestor")"
done
[ -d "$existing_ancestor" ] || fail "$existing_ancestor is no directory, so the key directory $key_dir cannot exist" \
  "move it or set SOPS_AGE_KEY_FILE"
if [ -d "$key_dir" ]; then
  # The directory the file lands in guards it, so a symlinked key directory is judged by its target.
  key_dir_mode="$(stat --dereference --format=%a "$key_dir")"
  [ "$key_dir_mode" = 700 ] || fail "$key_dir has mode $key_dir_mode, not 700" "chmod it to 700 to go on"
fi
[ ! -L "$key_file" ] || fail "$key_file is a link" "put the key file itself at that path"
if [ -e "$key_file" ]; then
  [ -f "$key_file" ] || fail "$key_file is no file" "move it away to go on"
  key_file_mode="$(stat --format=%a "$key_file")"
  [ "$key_file_mode" = 600 ] || fail "$key_file has mode $key_file_mode, not 600" "chmod it to 600 to go on"
  held_recipients="$(age-keygen -y "$key_file" 2>/dev/null)" ||
    fail "$key_file holds no age key that age-keygen reads" \
      "restore from your password manager the key whose recipient platform-secrets' .sops.yaml names"
  if grep --quiet '^age1pq1' <<<"$held_recipients"; then
    echo "secrets:new-key: $key_file already holds a hybrid key, nothing made; it holds \
$(recipient_labels "$held_recipients"); next, an agent runs mise run bootstrap:secrets"
    exit 0
  fi
fi
command -v wl-copy >/dev/null || fail "wl-copy is missing, and the key goes to the clipboard, never to the terminal" \
  "install wl-clipboard"

umask 077
clean_up_at_end on_exit

# A key pasted at either prompt would stay on the screen, so the terminal echoes nothing from here on. It suspends
# nothing either, as the shell turns the echo of a stopped job back on and a paste after `fg` would show the key. The
# task sets both itself: a `read -s` cut off by a signal would restore its own saved settings after on_exit. This comes
# before the key is made: a run without the terminal stops here, with no key on the clipboard.
if [ -t 0 ]; then
  terminal_settings="$(stty -g)"
  stty -echo susp undef
fi

# age-keygen writes the content of a key file to stdout, the private key on its last line.
new_key_text="$(age-keygen -pq 2>/dev/null)" || fail "age-keygen made no key" "run the task again"
new_key="${new_key_text##*$'\n'}"
new_recipient="$(printf '%s\n' "$new_key" | age-keygen -y)"
copy_secret new_key ||
  fail "wl-copy failed or did not finish copying the key" "run the task again in your desktop session"
new_key=""

if [ -n "$held_recipients" ]; then
  echo "secrets:new-key: the new hybrid key is on the clipboard. Save it as a NEW entry in your password manager. Keep \
the old entry and rename it: the old key alone opens everything stored before the move, an overwritten entry cannot be \
brought back, and this task cannot notice it. Once the new entry is saved, press Enter."
else
  echo "secrets:new-key: the new hybrid key is on the clipboard. Save it as a new entry in your password manager, then \
press Enter."
fi
read -r pasted || fail "the input ended before you pressed Enter" "run the task again"
pasted=""
entry_saved=true
# Else the clipboard could be pasted back, which would prove nothing. It still counts as holding a secret, as he copies a
# key again to paste it. It runs in the background, as bash runs a trap only once a foreground command returns, and the
# clean-up gives the terminal back.
clear_clipboard &
wait "$!" || fail "the clipboard could not be cleared, so a paste would prove nothing" \
  "copy something else over it and run the task again"

echo "secrets:new-key: the clipboard is empty now. Paste the key from your new entry here (it is not shown) and press \
Enter:"
while true; do
  read -r pasted || fail "the input ended before the new key was pasted" "run the task again"
  # The terminal suspends nothing, so a Ctrl-Z typed before the paste is a byte of the line.
  pasted="${pasted//$'\x1a'/}"
  [ "$(printf '%s\n' "$pasted" | age-keygen -y 2>/dev/null)" != "$new_recipient" ] || break
  echo "secrets:new-key: that is not the new key (empty, or another one). Copy the key from your new entry and paste it \
again (it is not shown); if you did not save it, press Ctrl-C and run the task again."
done
pasted=""

mkdir -p "$key_dir"
new_file="$(mktemp "$key_file.new.XXXXXX")"
{
  if [ -e "$key_file" ]; then
    cat "$key_file"
    [ -z "$(tail -c 1 "$key_file")" ] || echo
  fi
  printf '%s\n' "$new_key_text"
} >"$new_file"
new_key_text=""
# The key file may have changed while the prompts waited, and only the expected keys replace it.
[ "$(age-keygen -y "$new_file")" = "${held_recipients:+$held_recipients$'\n'}$new_recipient" ] ||
  fail "the new key file would not hold exactly the expected keys, as $key_file changed meanwhile" "run the task again"
mv --no-target-directory "$new_file" "$key_file"
