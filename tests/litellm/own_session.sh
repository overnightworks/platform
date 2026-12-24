# shellcheck shell=bash
# Sourced by the cells that run a `mise run` in a session or a terminal of its own, so that a cell can signal it, close
# or interrupt its terminal or paste at its prompts, waits for every process of it and ends no other.

# in_own_session, before a command and its arguments: starts them in a new session, whose id is the started process's
# pid. Python restores the signals' defaults first, since a background job of a script ignores INT, a runner may ignore
# the others and a shell cannot trap a signal it started with ignored.
in_own_session=(python3 -I -c '
import os, signal, sys
for name in ("SIGHUP", "SIGINT", "SIGTERM", "SIGPIPE"):
    signal.signal(getattr(signal, name), signal.SIG_DFL)
os.setsid()
os.execvp(sys.argv[1], sys.argv[1:])')

# go_tool_terms <process group>: what a Go program in that group does at a TERM sent to it, as yq and kubectl are: it takes
# the TERM again although it was started with it ignored, and ends. A stand-in calls it before it does its work, and goes
# on only when no signal to the group reaches it.
go_tool_terms() {
  python3 -I -c '
import os, signal, sys
signal.signal(signal.SIGTERM, signal.SIG_DFL)
os.killpg(int(sys.argv[1]), signal.SIGTERM)' "$1"
}

# signal_ends: every signal a task meets, as <reach>:<signal>:<seconds between the two>: HUP, INT and TERM twice to the
# process group, and HUP and TERM once to the `mise run` process alone, since mise can lose an INT sent to it alone.
signal_ends=()
for end_signal in HUP INT TERM; do
  for end_gap in 0 0.002 0.01 0.03; do signal_ends+=("group:$end_signal:$end_gap"); done
done
signal_ends+=(run:HUP:0 run:TERM:0)
unset end_signal end_gap
# The status a run ends with after each signal.
declare -A signal_status=([HUP]=129 [INT]=130 [TERM]=143)

# end_by_signal <signal end> <pid of the mise run, which leads its group>: delivers it.
end_by_signal() {
  local reach name gap
  IFS=: read -r reach name gap <<<"$1"
  if [ "$reach" = run ]; then
    kill "-$name" "$2"
    return
  fi
  kill "-$name" -- "-$2"
  sleep "$gap"
  kill "-$name" -- "-$2" 2>/dev/null || true
}

# in_terminal <close|interrupt> <file> <transcript> <command>...: runs the command as the leader of a terminal of its
# own; once the file holds something, types Ctrl-C, or closes the terminal and hangs up the command's process group, as
# the operator's shell does to its job, since mise passes a HUP on to its own child alone. Once it has typed or closed it
# writes <file>.acted, so that a stand-in can hold its call until then, and, once the command itself has ended and the
# prompt would be back, <file>.returned, while processes it left may run on. It writes what the terminal showed to the
# transcript and returns, once no process of the session is left, with the command's status.
# in_terminal paste <file> <transcript> <prompt>... -- <command>...: the same, but it types what the file holds at the
# first prompt, and a newline, at each of the prompts in turn, as an operator pastes, and waits for the command to end.
# in_terminal suspend ... as paste, but the command is a job of an interactive shell, and at each prompt Ctrl-Z comes
# before the paste: a job it stops is resumed with fg, and a terminal that suspends nothing takes the Ctrl-Z as input.
# in_terminal abort ... as paste, but it types Ctrl-C at the last prompt.
# in_terminal abort-twice ... as paste, but it types Ctrl-C at each of the last two prompts, the second of which says that
# the command still ends, so it waits for no hidden prompt there.
# in_terminal abort-double ... as abort, but it types a second Ctrl-C as soon as the echo is back, and after half a second
# at the latest.
# in_terminal interrupt-double ... as interrupt, with the second Ctrl-C of abort-double. The two can reach the command as
# one, so one that has not returned two seconds later gets one more, as a person would type it.
in_terminal() {
  python3 -I -c '
import os, pty, select, signal, subprocess, sys, termios, time

action, marker, transcript, command = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
prompts = []
if action in ("paste", "suspend", "abort", "abort-twice", "abort-double"):
    end = command.index("--")
    prompts, command = command[:end], command[end + 1:]
if action == "suspend":
    # A shell with job control takes the terminal back from a stopped job and turns its echo on, as the operator does.
    # Recursion, as a job that stops inside a loop of an interactive shell ends the loop.
    resume = ("resume() { status=$?; [ -z \"$(jobs -s)\" ] || { echo resumed; fg; resume; }; }; "
              "\"$@\"; resume; exit \"$status\"")
    command = ["bash", "--norc", "--noprofile", "-i", "-c", resume, "bash", *command]
session, terminal = pty.fork()
if session == 0:
    for name in ("SIGHUP", "SIGINT", "SIGTERM", "SIGPIPE"):
        signal.signal(getattr(signal, name), signal.SIG_DFL)
    os.execvp(command[0], command)
deadline = time.monotonic() + 60
shown = open(transcript, "wb", buffering=0)
unanswered = bytearray()


def members():
    return subprocess.run(["pgrep", "--session", str(session)], capture_output=True, text=True).stdout.split()


def give_up(why):
    for member in members():
        os.kill(int(member), signal.SIGKILL)
    sys.exit("in_terminal: " + why)


def show():
    if time.monotonic() > deadline:
        give_up("the command did not end")
    if not select.select([terminal], [], [], 0.005)[0]:
        return True
    try:
        data = os.read(terminal, 65536)
    except OSError:
        return False
    shown.write(data)
    unanswered.extend(data)
    return bool(data)


def await_hidden():
    # A hidden prompt has the echo off as it shows or turns it off right after. One that has not within 10 seconds is
    # typed at all the same, so the transcript holds what the operator would see.
    echo_deadline = time.monotonic() + 10
    while termios.tcgetattr(terminal)[3] & termios.ECHO and time.monotonic() < echo_deadline:
        show()


def marked():
    return os.path.exists(marker) and os.path.getsize(marker) > 0


def tell(event):
    open(marker + "." + event, "w").close()


status = None


def returned():
    global status
    if status is None:
        ended, code = os.waitpid(session, os.WNOHANG)
        if ended:
            status = code
            tell("returned")
    return status is not None


while not marked():
    if not show() and not marked():
        give_up("the command ended before it wrote " + marker)
pasted = None
aborted_at = prompts[-{"abort": 1, "abort-twice": 2, "abort-double": 1}[action]:] if action.startswith("abort") else []
for prompt in prompts:
    while prompt.encode() not in unanswered:
        if not show():
            give_up("the command ended before it showed " + prompt)
    if pasted is None:
        pasted = open(marker, "rb").read()
    if action != "abort-twice" or prompt != prompts[-1]:
        await_hidden()
    if action == "suspend":
        stops = termios.tcgetattr(terminal)[6][termios.VSUSP] != b"\0"
        unanswered.clear()
        os.write(terminal, b"\x1a")
        while stops and b"resumed" not in unanswered:
            if not show():
                give_up("the command ended at a Ctrl-Z")
        await_hidden()
    unanswered.clear()
    os.write(terminal, b"\x03" if prompt in aborted_at else pasted + b"\n")
if action in ("interrupt", "interrupt-double"):
    os.write(terminal, b"\x03")
if action in ("abort-double", "interrupt-double"):
    latest = time.monotonic() + 0.5
    while not termios.tcgetattr(terminal)[3] & termios.ECHO and time.monotonic() < latest and show():
        pass
    os.write(terminal, b"\x03")
again = time.monotonic() + 2 if action == "interrupt-double" else None
if action != "close":
    tell("acted")
    while show():
        if not returned() and again and time.monotonic() > again:
            os.write(terminal, b"\x03")
            again = None
os.close(terminal)
if action == "close":
    try:
        os.killpg(session, signal.SIGHUP)
    except ProcessLookupError:
        pass
    tell("acted")
while not returned():
    if time.monotonic() > deadline:
        give_up("the command did not end")
    time.sleep(0.005)
while members():
    if time.monotonic() > deadline:
        give_up("a process of the command was left")
    time.sleep(0.005)
code = os.waitstatus_to_exitcode(status)
sys.exit(code if code >= 0 else 128 - code)' "$@"
}

# wait_for_file <file> <pid>: returns once the file holds something; returns 1 when the process ends first or after 60
# seconds.
wait_for_file() {
  local deadline=$((SECONDS + 60))
  until [ -s "$1" ]; do
    kill -0 "$2" 2>/dev/null || break
    [ "$SECONDS" -lt "$deadline" ] || break
    sleep 0.01
  done
  [ -s "$1" ]
}

# end_session <session id>: kills every process left in the session.
end_session() {
  local member
  for member in $(pgrep --session "$1"); do kill -KILL "$member" 2>/dev/null || true; done
}

# wait_for_session <session id>: returns once no process of the session is left; after 60 seconds it kills what is left
# and returns 1.
wait_for_session() {
  timeout 60 bash -c 'while pgrep --session "$0" >/dev/null; do sleep 0.02; done' "$1" || {
    end_session "$1"
    return 1
  }
}
