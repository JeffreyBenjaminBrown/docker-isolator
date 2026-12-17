#!/usr/bin/env bash
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
iso="$tmp/docker-isolator"
mkdir -p "$iso"
cp -a "$here/docker-isolator" "$here/bash" "$here/profiles" "$here/trusted" "$iso/"
mkdir -p "$iso/projects" "$tmp/bin" "$tmp/networks"

cat > "$tmp/bin/docker" <<'DOCKER'
#!/usr/bin/env bash
set -euo pipefail
log="${FAKE_DOCKER_LOG:?}"
printf 'docker' >> "$log"; printf ' <%s>' "$@" >> "$log"; printf '\n' >> "$log"
case "${1:-} ${2:-}" in
  'container inspect') exit 1 ;;
  'network inspect') [ -e "$FAKE_NETWORKS/${3:-}" ] && exit 0 || exit 1 ;;
  'network create') touch "$FAKE_NETWORKS/${@: -1}"; echo fake-network; exit 0 ;;
esac
case "${1:-}" in
  ps) exit 0 ;;
  inspect) exit 1 ;;
  run) echo fake-container; exit 0 ;;
esac
exit 0
DOCKER
chmod +x "$tmp/bin/docker"

# Ordinary SKG checkout.
skg="$iso/projects/skg3"
mkdir -p "$skg/.git/hooks" "$skg/data" "$skg/.codex/homestate"
cat > "$skg/.git/config" <<'CFG'
[core]
  bare = false
[remote "origin"]
  url = git@github.com:JeffreyBenjaminBrown/skg.git
CFG
printf 'ref: refs/heads/main\n' > "$skg/.git/HEAD"
printf 'port = 1730\n' > "$skg/data/skgconfig.toml"
printf 'legacy\n' > "$skg/.codex/homestate/history.jsonl"

log="$tmp/skg.log"
FAKE_DOCKER_LOG="$log" FAKE_NETWORKS="$tmp/networks" PATH="$tmp/bin:$PATH" \
DOCKER_ISOLATOR_STATE_HOME="$tmp/state-skg" \
  "$iso/docker-isolator" launch "$skg" >/dev/null

grep -F -- '<--publish> <127.0.0.1:1730:1730>' "$log" >/dev/null
grep -F -- "source=$skg/.git,target=/home/ubuntu/host/.git" "$log" >/dev/null
grep -F -- 'target=/home/ubuntu/host/.git/config,readonly' "$log" >/dev/null
grep -F -- 'target=/home/ubuntu/host/.git/hooks,readonly' "$log" >/dev/null
grep -F -- 'target=/home/ubuntu/.codex/hooks.json,readonly' "$log" >/dev/null
grep -F -- 'target=/home/ubuntu/.codex/config.toml,readonly' "$log" >/dev/null
grep -F -- '<--cap-drop> <ALL>' "$log" >/dev/null
grep -F -- '<no-new-privileges=true>' "$log" >/dev/null
# A simple checkout's project mount is writable, so the image's CARGO_HOME
# (inside it) stands.
if grep -F -- 'CARGO_HOME' "$log" >/dev/null; then
  echo 'simple layout overrode CARGO_HOME' >&2; exit 1
fi

# A second launch of the same state must refresh its read-only protected files
# by replacing them, rather than attempting to overwrite them in place.
FAKE_DOCKER_LOG="$log" FAKE_NETWORKS="$tmp/networks" PATH="$tmp/bin:$PATH" \
DOCKER_ISOLATOR_STATE_HOME="$tmp/state-skg" \
  "$iso/docker-isolator" launch "$skg" --container skg3-second >/dev/null

# Synthetic version of the uploaded MIDI relative-worktree layout.
midi="$iso/projects/midi"
wt="$midi/worktrees/main"
gd="$midi/.bare/worktrees/main"
mkdir -p "$midi/.bare/hooks" "$gd" "$wt/drum-samples"
printf 'gitdir: ./.bare\n' > "$midi/.git"
cat > "$midi/.bare/config" <<'CFG'
[core]
  bare = true
[remote "origin"]
  url = git@github.com:JeffreyBenjaminBrown/live-midi.git
[extensions]
  relativeWorktrees = true
CFG
printf 'gitdir: ../../.bare/worktrees/main\n' > "$wt/.git"
printf '../../..\n' > "$gd/unused"  # irrelevant, catches overly broad parsers
printf '../..\n' > "$gd/commondir"
printf '../../../worktrees/main/.git\n' > "$gd/gitdir"
printf 'ref: refs/heads/main\n' > "$gd/HEAD"
printf 'gitdir: ../../.bare/modules/drum-samples\n' > "$wt/drum-samples/.git"

log="$tmp/midi.log"
FAKE_DOCKER_LOG="$log" FAKE_NETWORKS="$tmp/networks" PATH="$tmp/bin:$PATH" \
DOCKER_ISOLATOR_STATE_HOME="$tmp/state-midi" \
  "$iso/docker-isolator" launch "$wt" >/dev/null

grep -F -- '<--network> <host>' "$log" >/dev/null
grep -F -- '<--cap-add> <SYS_NICE>' "$log" >/dev/null
if grep -F -- '/tmp/.X11-unix' "$log" >/dev/null; then
  echo 'midi profile exposed X11' >&2; exit 1
fi
grep -F -- "source=$midi,target=/home/ubuntu/host,readonly" "$log" >/dev/null
grep -F -- "source=$wt,target=/home/ubuntu/host/worktrees/main" "$log" >/dev/null
grep -F -- "source=$midi/.bare,target=/home/ubuntu/host/.bare" "$log" >/dev/null
grep -F -- 'target=/home/ubuntu/host/worktrees/main/.git,readonly' "$log" >/dev/null
ptr="$(find "$tmp/state-midi" -name worktree-dot-git -type f -print -quit)"
grep -Fx 'gitdir: ../../.bare/worktrees/main' "$ptr" >/dev/null
# The family root is read-only, so cargo gets a writable home in state.
cargo_state="$(find "$tmp/state-midi" -maxdepth 2 -name cargo -type d -print -quit)"
[ -n "$cargo_state" ]
grep -F -- "<type=bind,source=$cargo_state,target=/home/ubuntu/.cargo>" "$log" >/dev/null
grep -F -- '<-e> <CARGO_HOME=/home/ubuntu/.cargo>' "$log" >/dev/null

# Read-only Git mode keeps worktree files writable but mounts metadata RO.
log="$tmp/readonly.log"
FAKE_DOCKER_LOG="$log" FAKE_NETWORKS="$tmp/networks" PATH="$tmp/bin:$PATH" \
DOCKER_ISOLATOR_STATE_HOME="$tmp/state-readonly" \
  "$iso/docker-isolator" launch "$skg" --git-mode readonly --container skg3-ro >/dev/null
grep -F -- "source=$skg/.git,target=/home/ubuntu/host/.git,readonly" "$log" >/dev/null

# The EKG profile exposes serial and raw-USB devices and one loopback port,
# nothing broader.
ekg="$iso/projects/diy_ekg"
mkdir -p "$ekg/.git/hooks"
printf '[core]\n  bare = false\n' > "$ekg/.git/config"
printf 'ref: refs/heads/main\n' > "$ekg/.git/HEAD"
mkdir -p "$ekg/diy"
printf 'port = 8250\n' > "$ekg/diy/ekg.toml"
log="$tmp/ekg.log"
# SKG_CONFIG belongs to the skg profile; the ekg launch must ignore it.
FAKE_DOCKER_LOG="$log" FAKE_NETWORKS="$tmp/networks" PATH="$tmp/bin:$PATH" \
DOCKER_ISOLATOR_STATE_HOME="$tmp/state-ekg" SKG_CONFIG=/nonexistent.toml \
  "$iso/docker-isolator" launch "$ekg" >/dev/null 2>&1
grep -F -- 'source=/dev,target=/hostdev,readonly,bind-recursive=disabled' "$log" >/dev/null
grep -F -- "<--device-cgroup-rule> <c 166:* rmw>" "$log" >/dev/null
grep -F -- "<--device-cgroup-rule> <c 188:* rmw>" "$log" >/dev/null
# ('! grep' would not trip set -e, hence the explicit test.)
grep -F -- "<--publish> <127.0.0.1:8250:8250>" "$log" >/dev/null
if grep -E -- '<--network> <host>|/tmp/.X11-unix|/dev/snd' "$log" >/dev/null; then
  echo 'ekg profile exposed host network, X11 or ALSA' >&2; exit 1
fi

# A profile that still sets the removed PROFILE_X11 must be refused.
cp "$iso/profiles/ekg.sh" "$tmp/ekg.sh.orig"
printf 'PROFILE_X11=1\n' >> "$iso/profiles/ekg.sh"
if out="$(DOCKER_ISOLATOR_STATE_HOME="$tmp/state-x11" \
      "$iso/docker-isolator" describe "$ekg" 2>&1)"; then
  echo 'a profile setting PROFILE_X11 was accepted' >&2; exit 1
fi
grep -F 'PROFILE_X11' <<<"$out" >/dev/null
cp "$tmp/ekg.sh.orig" "$iso/profiles/ekg.sh"

# A project without its own .git must be refused with a clear message,
# even when projects/ itself holds a stray .git.
mkdir -p "$iso/projects/.git" "$iso/projects/nogit"
if out="$(DOCKER_ISOLATOR_STATE_HOME="$tmp/state-nogit" \
      "$iso/docker-isolator" describe "$iso/projects/nogit" 2>&1)"; then
  echo 'a project without .git was accepted' >&2; exit 1
fi
grep -F 'could not find a .git entry' <<<"$out" >/dev/null
rm -rf "$iso/projects/.git" "$iso/projects/nogit"

# describe must not create persistent state.
rm -rf "$tmp/describe-state"
DOCKER_ISOLATOR_STATE_HOME="$tmp/describe-state" \
  "$iso/docker-isolator" describe "$wt" >/dev/null
[ ! -e "$tmp/describe-state" ]

echo 'smoke tests passed'
