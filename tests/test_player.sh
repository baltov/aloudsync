#!/bin/sh
# Tests for aloudplayer.sh that run off the Kindle (no lipc, no GStreamer).
# Run from the repository root: sh tests/test_player.sh
set -u
PLAYER="$(pwd)/plugin/aloudsync.koplugin/aloudplayer.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fails=0; count=0

check() {
    count=$((count + 1))
    if [ "$2" != "$3" ]; then
        fails=$((fails + 1))
        echo "FAIL $1: got '$2', want '$3'" >&2
    fi
}

run() { BASE="$TMP/state" AUDIO_ROOT="$TMP/books" sh "$PLAYER" "$@"; }

sh -n "$PLAYER"; check "syntax" "$?" 0

mkdir -p "$TMP/books/audiobooks/Some Dir" "$TMP/state"
: > "$TMP/books/audiobooks/Some Dir/My Book.M4B"
: > "$TMP/books/audiobooks/My Book Two.mp3"
: > "$TMP/books/audiobooks/other.m4b"

check "findaudio name with spaces, any case" "$(run findaudio "my book")" "$TMP/books/audiobooks/Some Dir/My Book.M4B"
check "findaudio exact name only" "$(run findaudio "My Book T")" ""
check "findaudio no match" "$(run findaudio "absent")" ""
check "findaudio empty stem fails" "$(run findaudio ""; echo $?)" 1

FFMPEG_PATH=/nonexistent run play "$TMP/books/audiobooks/other.m4b" 0 1.0 "Book -n"
check "play without ffmpeg: status" "$(cat "$TMP/state/status")" error
check "an error is recorded for the book played" "$(cat "$TMP/state/book")" "Book -n"
check "play without ffmpeg: reason" "$(cat "$TMP/state/error")" ffmpeg_missing

FFMPEG_PATH=/bin/echo run play "$TMP/books/nothing.m4b" 0 1.0
check "play missing audio: reason" "$(cat "$TMP/state/error")" audio_missing

if [ ! -x /usr/bin/gst-launch-0.10 ] && [ ! -x /usr/bin/gst-launch-1.0 ] && [ ! -x /usr/bin/gst-launch ]; then
    FFMPEG_PATH=/bin/echo run play "$TMP/books/audiobooks/other.m4b" 0 1.0
    check "play without gstreamer: reason" "$(cat "$TMP/state/error")" no_gstreamer
fi

run stop
check "stop: status" "$(cat "$TMP/state/status")" stopped
check "stop clears the error" "$(run stop; cat "$TMP/state/status")" stopped

run bogus 2>/dev/null; check "unknown command exit code" "$?" 2

# listen starts one Bluetooth listener and keeps it; unlisten stops it
mkdir -p "$TMP/bin"
cat > "$TMP/bin/lipc-wait-event" <<'EOS'
#!/bin/sh
echo "BTavrcpCommand 0"
exec sleep 30
EOS
chmod 755 "$TMP/bin/lipc-wait-event"
lrun() { PATH="$TMP/bin:$PATH" run "$@"; }
rm -f "$TMP/state/listen.pid"
lrun listen; sleep 1
lpid=$(cat "$TMP/state/listen.pid" 2>/dev/null)
check "listen without a pid file starts a listener" "$(kill -0 "${lpid:-x}" 2>/dev/null && echo up)" up
check "listener writes Bluetooth events" "$(cat "$TMP/state/bt")" "BTavrcpCommand 0"
lrun listen
check "second listen keeps the listener" "$(cat "$TMP/state/listen.pid")" "$lpid"
lrun unlisten; sleep 0.2
check "unlisten stops it" "$(kill -0 "${lpid:-x}" 2>/dev/null && echo up || echo down)" down

# Headphones: the Kindle drops them after a few idle minutes and does not
# bring them back; the player asks for them again by the addresses the Kindle
# keeps for reconnecting. Stand-ins for lipc: BTstate is read from a file,
# BTenable takes it from 0 (off) to 1, and Connect to the known address makes
# it 2 (connected); any other address never answers.
cat > "$TMP/bin/lipc-get-prop" <<EOS
#!/bin/sh
[ "\$2" = BTstate ] && cat "$TMP/btstate"
EOS
cat > "$TMP/bin/lipc-set-prop" <<EOS
#!/bin/sh
echo "\$*" >> "$TMP/lipc.log"
[ "\$3" = BTenable ] && [ "\$(cat "$TMP/btstate")" = 0 ] && echo 1 > "$TMP/btstate"
[ "\$3" = Connect ] && [ "\$4" = "AA:BB:CC:6A:37:11" ] && echo 2 > "$TMP/btstate"
exit 0
EOS
chmod 755 "$TMP/bin/lipc-get-prop" "$TMP/bin/lipc-set-prop"
printf '[BT_RECONNECT_LIST]\nBT_RECONNECT_DEVICES=AA:BB:CC:6A:37:11;\n' > "$TMP/reconnect.conf"
printf '[BT_RECONNECT_LIST]\nBT_RECONNECT_DEVICES=11:22:33:44:55:66;\n' > "$TMP/silent.conf"
hrun() { BT_LIST="$TMP/reconnect.conf" lrun "$@"; }
echo 2 > "$TMP/btstate"
check "headphones connected" "$(hrun headphones)" connected
echo 1 > "$TMP/btstate"
check "headphones dropped" "$(hrun headphones)" "not connected"
echo 2 > "$TMP/btstate"

# The play path with real ffmpeg and a stand-in for gst-launch that reads the
# FIFO at the rate a 44.1 kHz stereo sink would.
FF=$(command -v ffmpeg)
if [ -n "$FF" ]; then
    GST="$TMP/gst-launch-1.0"
    cat > "$GST" <<'EOS'
#!/bin/sh
while :; do
    n=$(dd bs=17640 count=1 2>/dev/null | wc -c)
    [ "$n" -gt 0 ] || exit 0
    sleep 0.1
done
EOS
    chmod 755 "$GST"
    "$FF" -v error -y -f lavfi -i "anullsrc=r=44100:cl=stereo" -t 30 -c:a aac "$TMP/long.m4a"
    "$FF" -v error -y -f lavfi -i "anullsrc=r=44100:cl=stereo" -t 1 -c:a aac "$TMP/short.m4a"
    prun() {
        PATH="$TMP/bin:$PATH" BT_LIST="${BT_LIST:-$TMP/reconnect.conf}" BASE="$TMP/state" \
            FFMPEG_PATH="$FF" GST_PATH="$GST" sh "$PLAYER" "$@"
    }
    ours() { ps -ax -o command 2>/dev/null | grep -F "$TMP" | grep -v grep | grep -c -E 'ffmpeg|gst-launch'; }

    # quick taps: each play starts in the background, as the plugin runs it
    prun play "$TMP/long.m4a" 0 1.0 &
    sleep 0.3; prun play "$TMP/long.m4a" 5 1.0 &
    sleep 0.3; prun play "$TMP/long.m4a" 10 0.8 "Some Book" &
    sleep 7
    check "overlapping plays leave one stream (ffmpeg + gst)" "$(ours)" 2
    check "the last play wins" "$(cat "$TMP/state/start")" "10 0.8"
    check "play records the book its audio is for" "$(cat "$TMP/state/book" 2>/dev/null)" "Some Book"
    prun pause; prun resume
    check "pause and resume keep the book" "$(cat "$TMP/state/book" 2>/dev/null)" "Some Book"
    prun stop
    sleep 1
    check "overlapping plays then stop leave no stream" "$(ours)" 0
    check "overlapping plays then stop: status" "$(cat "$TMP/state/status")" stopped

    prun play "$TMP/long.m4a" 0 1.0
    sleep 2
    check "progress keeps only the last value" "$(wc -l < "$TMP/state/progress" | tr -d ' ')" 1
    check "progress is the output time" "$(grep -c '^out_time_us=[0-9]*$' "$TMP/state/progress")" 1
    prun pause
    a=$(cat "$TMP/state/progress"); sleep 1; b=$(cat "$TMP/state/progress")
    check "pause freezes the position" "$a" "$b"
    prun resume
    check "resume: status" "$(cat "$TMP/state/status")" playing
    prun stop

    # play brings dropped headphones back before it starts
    echo 1 > "$TMP/btstate"; : > "$TMP/lipc.log"
    prun play "$TMP/long.m4a" 0 1.0
    check "play reconnects the headphones" "$(cat "$TMP/btstate") $(cat "$TMP/state/status")" "2 playing"
    check "play asks for the known headphones once" "$(grep -c 'Connect AA:BB:CC:6A:37:11' "$TMP/lipc.log")" 1
    prun stop
    : > "$TMP/lipc.log"
    prun play "$TMP/long.m4a" 0 1.0
    check "play with headphones connected asks for nothing" "$(grep -c Connect "$TMP/lipc.log")" 0
    prun stop
    # with Bluetooth off, play switches it on and then asks for them
    echo 0 > "$TMP/btstate"
    prun play "$TMP/long.m4a" 0 1.0
    check "play with Bluetooth off connects" "$(cat "$TMP/btstate") $(cat "$TMP/state/status")" "2 playing"
    prun stop
    # and stops with a reason when none answers
    for list in none silent; do
        echo 1 > "$TMP/btstate"
        BT_WAIT=1 BT_LIST="$TMP/$list.conf" prun play "$TMP/long.m4a" 0 1.0
        check "play without headphones ($list): reason" \
            "$(cat "$TMP/state/status") $(cat "$TMP/state/error" 2>/dev/null)" "error no_headphones"
        check "play without headphones ($list): no stream" "$(ours)" 0
    done
    # a stop given while play waits for them wins
    echo 1 > "$TMP/btstate"
    BT_WAIT=6 BT_LIST="$TMP/silent.conf" prun play "$TMP/long.m4a" 0 1.0 &
    p=$!
    sleep 1; t0=$(date +%s); prun stop; t1=$(date +%s); wait "$p"
    check "stop during the wait: play gives way" "$? $(cat "$TMP/state/error" 2>/dev/null)" "0 "
    check "stop during the wait: stop does not wait it out" "$(( t1 - t0 < 4 ))" 1
    check "stop during the wait: status" "$(cat "$TMP/state/status")" stopped
    check "stop during the wait: no stream" "$(ours)" 0
    echo 2 > "$TMP/btstate"

    prun play "$TMP/short.m4a" 0 1.0
    sleep 4
    check "stream end: status" "$(cat "$TMP/state/status")" ended
    check "stream end: pid files gone" "$(ls "$TMP/state" | grep -c '\.pid$')" 0
    check "stream end: no process left" "$(ours)" 0
fi

echo "player: $count checks, $fails failed"
[ "$fails" = 0 ]
