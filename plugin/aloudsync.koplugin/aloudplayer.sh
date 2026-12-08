#!/bin/sh
# aloudplayer.sh: audiobook player for a jailbroken Kindle, driven by the
# aloudsync KOReader plugin.
#
# ffmpeg decodes the audiobook into a FIFO and the Kindle's own GStreamer
# (gst-launch with mixersink) plays it to the Bluetooth headphones. atempo
# changes the speed without changing the pitch.
#
#   aloudplayer.sh play <file> <start_seconds> <speed> [<book>]
#   aloudplayer.sh pause | resume | stop
#   aloudplayer.sh findaudio <book_stem>   print the audiobook named like the book
#   aloudplayer.sh listen | unlisten       Bluetooth events into $BASE/bt
#   aloudplayer.sh wifioff | wifion        Wi-Fi off with Bluetooth kept, and back
#   aloudplayer.sh radios                  Wi-Fi and Bluetooth state
#   aloudplayer.sh headphones              "connected" or "not connected"
#
# State lives in $BASE (tmpfs):
#   start     "<start_seconds> <speed>" of the running stream
#   book      the book the stream was started for (the plugin's book name)
#   status    playing | paused | stopped | ended | error
#   error     why, when status is error: ffmpeg_missing | audio_missing |
#             no_gstreamer | no_headphones | ffmpeg_failed
#   progress  "out_time_us=N": ffmpeg's latest output time (after atempo)
#
# play, pause, resume and stop run one at a time (lock directory $BASE/lock),
# so quick repeated taps cannot leave a second stream running, and the last
# play or stop given wins.
#
# busybox ash: no bash-isms, no pgrep.

BASE=${BASE:-/tmp/aloudsync}
AUDIO_ROOT=${AUDIO_ROOT:-/mnt/us}
FFMPEG_PATH=${FFMPEG_PATH:-/mnt/us/aloud/bin/ffmpeg-armhf}
GST_PATH=${GST_PATH:-}       # gst-launch to use; found in /usr/bin when empty
STAGE=/var/tmp/aloudsync-bin
# the Bluetooth devices the Kindle reconnects to, as it keeps them
BT_LIST=${BT_LIST:-/var/local/system/bt_reconnect_list.conf}
BT_WAIT=${BT_WAIT:-8}        # seconds for Bluetooth, and then each device, to answer

STARTF=$BASE/start
BOOKF=$BASE/book
STATUSF=$BASE/status
ERRORF=$BASE/error
PROGF=$BASE/progress
FIFO=$BASE/fifo
PFIFO=$BASE/progress.fifo
LOCK=$BASE/lock
LATEST=$BASE/latest
FFPID=$BASE/ffmpeg.pid
GSTPID=$BASE/gst.pid
AWKPID=$BASE/awk.pid
LPID=$BASE/listen.pid

mkdir -p "$BASE" 2>/dev/null

set_status() { echo "$1" > "$STATUSF"; }

fail() {
    echo "$1" > "$ERRORF"
    set_status error
    exit 1
}

pid_from() { cat "$1" 2>/dev/null; }

# busybox kill -0 "" succeeds, so an empty pid must be ruled out first
alive() { [ -n "$1" ] && kill -0 "$1" 2>/dev/null; }

nap() { usleep "$1" 2>/dev/null || sleep 1; }

# take the lock, waiting for the command that holds it; a lock whose holder
# has died is taken over, and after 15 s of waiting so is any lock
lock() {
    i=0
    while ! mkdir "$LOCK" 2>/dev/null; do
        holder=$(pid_from "$LOCK/pid")
        if [ -n "$holder" ] && ! alive "$holder"; then
            rm -rf "$LOCK"
            continue
        fi
        i=$((i + 1))
        if [ "$i" -gt 150 ]; then rm -rf "$LOCK"; continue; fi
        nap 100000
    done
    echo "$1" > "$LOCK/pid"
}

unlock() { rm -rf "$LOCK"; }

# ffmpeg may sit on a vfat partition that will not execute it: then a copy in
# tmpfs is run instead
resolve_ffmpeg() {
    [ -f "$FFMPEG_PATH" ] || return 1
    if [ -x "$FFMPEG_PATH" ]; then echo "$FFMPEG_PATH"; return 0; fi
    mkdir -p "$STAGE" 2>/dev/null
    cp -f "$FFMPEG_PATH" "$STAGE/ffmpeg" 2>/dev/null && chmod 755 "$STAGE/ffmpeg" 2>/dev/null
    [ -x "$STAGE/ffmpeg" ] && { echo "$STAGE/ffmpeg"; return 0; }
    return 1
}

find_gst() {
    if [ -n "$GST_PATH" ]; then
        [ -x "$GST_PATH" ] && { echo "$GST_PATH"; return 0; }
        return 1
    fi
    for g in /usr/bin/gst-launch-0.10 /usr/bin/gst-launch-1.0 /usr/bin/gst-launch; do
        [ -x "$g" ] && { echo "$g"; return 0; }
    done
    return 1
}

# GStreamer 0.10 takes the old raw-int caps; 1.0 takes audio/x-raw
caps_for() {
    case "$1" in
        *0.10*) echo "audio/x-raw-int, endianness=1234, signed=true, width=16, depth=16, rate=$2, channels=$3" ;;
        *) echo "audio/x-raw, format=S16LE, layout=interleaved, rate=$2, channels=$3" ;;
    esac
}

# Ask mixersink what it accepts: a 44.1 kHz stream on a 48 kHz mixer plays at
# the wrong pitch. The answer does not change, so it is kept in $BASE.
pick_rate() {
    if [ -f "$BASE/rate" ] && [ -f "$BASE/ch" ]; then
        RATE=$(cat "$BASE/rate"); CH=$(cat "$BASE/ch"); return 0
    fi
    RATE=44100; CH=2
    case "$1" in
        *0.10*) GI=$(dirname "$1")/gst-inspect-0.10 ;;
        *) GI=$(dirname "$1")/gst-inspect-1.0 ;;
    esac
    if [ -x "$GI" ]; then
        t=$(timeout 8 "$GI" mixersink 2>/dev/null | tr -d ' ')
        case "$t" in *48000*) RATE=48000 ;; esac
        case "$t" in *channels=1*) CH=1 ;; esac
    fi
    echo "$RATE" > "$BASE/rate"; echo "$CH" > "$BASE/ch"
}

# The Kindle keeps the Bluetooth radio asleep and the volume daemon stopped
# while KOReader runs; without waking them the stream plays and nothing is heard.
wake_audio() {
    killall -CONT awesome cvm volumd 2>/dev/null
    lipc-set-prop -s com.lab126.btfd BTenable 0:1 >/dev/null 2>&1
    sleep 1
}

# BTstate: 0 Bluetooth off, 1 on with nothing connected, 2 headphones connected
bt_state() { lipc-get-prop com.lab126.btfd BTstate 2>/dev/null; }

# The Kindle drops the headphones after a few minutes without sound (its own
# Bluetooth power saving: "btfdPowerSave ... Disconnect BT on timeout") and
# does not bring them back by itself. They are asked for again by the
# addresses the Kindle keeps for reconnecting. Waiting stops early when a
# newer play or stop has been given.
superseded() { [ "$(pid_from "$LATEST")" != "$$" ]; }

# wait up to BT_WAIT seconds until BTstate is at least $1
bt_wait() {
    until=$(( $(date +%s) + BT_WAIT ))
    while [ "$(date +%s)" -le "$until" ]; do
        [ "$(bt_state)" -ge "$1" ] 2>/dev/null && return 0
        superseded && return 1
        nap 100000
    done
    return 1
}

connect_headphones() {
    [ "$(bt_state)" = 2 ] && return 0
    bt_wait 1 || return 1      # Bluetooth just switched on by wake_audio
    addrs=$(sed -n 's/^BT_RECONNECT_DEVICES=//p' "$BT_LIST" 2>/dev/null | tr ';' ' ')
    for a in $addrs; do
        lipc-set-prop -s com.lab126.btfd Connect "$a" >/dev/null 2>&1
        bt_wait 2 && return 0
        superseded && return 1
    done
    return 1
}

kill_stream() {
    killed=""
    for f in "$FFPID" "$GSTPID" "$AWKPID"; do
        pid=$(pid_from "$f")
        rm -f "$f"
        [ -n "$pid" ] && kill -9 "$pid" 2>/dev/null && killed=1
    done
    rm -f "$FIFO" "$PFIFO"
    # give mixersink time to let go of its input before a new stream opens it
    [ -n "$killed" ] && sleep 1
    return 0
}

signal_stream() {
    for f in "$FFPID" "$GSTPID"; do
        pid=$(pid_from "$f")
        [ -n "$pid" ] && kill "-$1" "$pid" 2>/dev/null
    done
    return 0
}

# The newest play or stop is the one that counts: a play that was overtaken
# while it waited for the lock does nothing (quick taps on "back 30 seconds"
# end at the last one, without playing the ones in between).
case "$1" in
play|stop) echo $$ > "$LATEST" ;;
esac
case "$1" in
play|pause|resume|stop)
    lock $$
    trap unlock EXIT
    ;;
esac

case "$1" in
play)
    FILE="$2"; START="${3:-0}"; SPEED="${4:-1.0}"; BOOK="${5:-}"
    [ "$(pid_from "$LATEST")" = "$$" ] || exit 0
    kill_stream
    rm -f "$PROGF" "$ERRORF"
    set_status stopped
    # first, so that a failure below is reported to the book that played
    printf '%s\n' "$BOOK" > "$BOOKF"
    FFMPEG=$(resolve_ffmpeg) || fail ffmpeg_missing
    [ -f "$FILE" ] || fail audio_missing
    GST=$(find_gst) || fail no_gstreamer
    wake_audio
    connect_headphones || { superseded && exit 0; fail no_headphones; }
    pick_rate "$GST"
    mkfifo "$FIFO" "$PFIFO" 2>/dev/null
    "$GST" -q fdsrc fd=0 '!' "$(caps_for "$GST" "$RATE" "$CH")" '!' mixersink \
        < "$FIFO" >/dev/null 2>&1 &
    echo $! > "$GSTPID"
    # ffmpeg's progress report grows for as long as it plays; only the latest
    # output time is kept
    awk -v out="$PROGF" '/^out_time_us=/ { print > out; close(out) }' \
        < "$PFIFO" >/dev/null 2>&1 &
    echo $! > "$AWKPID"
    echo "$START $SPEED" > "$STARTF"
    set_status playing
    # No -re: mixersink's queue is ~93 ms, so real-time pacing starves it on
    # any disk stall; the FIFO paces ffmpeg instead and absorbs the stalls.
    # The watcher records how the stream ended once the last sample has been
    # played, unless a newer command has replaced this stream (the pid file
    # then names another process or none).
    (
        trap - EXIT
        "$FFMPEG" -nostdin -y -v error -progress "$PFIFO" -stats_period 0.2 \
            -threads 2 -filter_threads 1 -ss "$START" -i "$FILE" \
            -filter:a "atempo=$SPEED" -f s16le -ar "$RATE" -ac "$CH" "$FIFO" \
            >/dev/null 2>&1 &
        me=$!
        echo "$me" > "$FFPID"
        wait "$me"
        rc=$?
        gst=$(pid_from "$GSTPID")
        while [ "$rc" = 0 ] && alive "$gst"; do nap 200000; done
        lock "$(sh -c 'echo $PPID')"
        if [ "$(pid_from "$FFPID")" = "$me" ]; then
            if [ "$rc" = 0 ]; then
                set_status ended
            else
                echo ffmpeg_failed > "$ERRORF"
                set_status error
            fi
            rm -f "$FFPID" "$GSTPID" "$AWKPID" "$FIFO" "$PFIFO"
        fi
        unlock
    ) >/dev/null 2>&1 &
    ;;
pause)
    signal_stream STOP
    set_status paused
    ;;
resume)
    signal_stream CONT
    set_status playing
    ;;
stop)
    kill_stream
    rm -f "$ERRORF"
    set_status stopped
    ;;
findaudio)
    # the audiobook whose file name, without extension, is the book's name
    want=$(printf '%s' "$2" | tr 'A-Z' 'a-z')
    [ -n "$want" ] || exit 1
    find "$AUDIO_ROOT" -maxdepth 4 -type f \( -iname '*.m4b' -o -iname '*.m4a' \
        -o -iname '*.mp3' -o -iname '*.ogg' -o -iname '*.opus' \) 2>/dev/null |
    while IFS= read -r f; do
        name=$(basename "$f" | tr 'A-Z' 'a-z')
        if [ "${name%.*}" = "$want" ]; then echo "$f"; break; fi
    done
    ;;
listen)
    # one lipc listener for the headphone buttons (AVRCP) and the other
    # Bluetooth events; the plugin reads the new lines of $BASE/bt
    alive "$(pid_from "$LPID")" && exit 0
    : > "$BASE/bt"
    lipc-wait-event -m com.lab126.btfd '*' >> "$BASE/bt" 2>/dev/null </dev/null &
    echo $! > "$LPID"
    ;;
unlisten)
    pid=$(pid_from "$LPID")
    [ -n "$pid" ] && kill "$pid" 2>/dev/null
    rm -f "$LPID"
    ;;
wifioff)
    # KOReader's Wi-Fi switch sets com.lab126.cmd wirelessEnable 0, the switch
    # for every radio, which takes Bluetooth down too; wifid enable 0 alone is
    # undone by the connection manager within seconds. Telling the connection
    # manager to keep the wifi interface disabled holds Wi-Fi off while the
    # radio switch stays on, so Bluetooth stays up. Checked on a Paperwhite 5,
    # firmware 5.19.2: Wi-Fi stays off, headphones reconnect in about 2 s.
    echo "{ wifi = (1), wan = (0) }" | lipc-hash-prop com.lab126.cmd disableInterfaces >/dev/null 2>&1
    lipc-set-prop -i com.lab126.cmd wirelessEnable 1 >/dev/null 2>&1
    ;;
wifion)
    echo "{ wifi = (0), wan = (0) }" | lipc-hash-prop com.lab126.cmd disableInterfaces >/dev/null 2>&1
    lipc-set-prop -i com.lab126.cmd wirelessEnable 1 >/dev/null 2>&1
    lipc-set-prop -i com.lab126.wifid enable 1 >/dev/null 2>&1
    ;;
headphones)
    if [ "$(bt_state)" = 2 ]; then echo connected; else echo "not connected"; fi
    ;;
radios)
    echo "wifi=$(lipc-get-prop com.lab126.wifid enable 2>/dev/null) cm=$(lipc-get-prop com.lab126.wifid cmState 2>/dev/null) bt=$(bt_state)"
    ;;
*)
    echo "usage: aloudplayer.sh play|pause|resume|stop|findaudio|listen|unlisten|wifioff|wifion|radios|headphones ..." >&2
    exit 2
    ;;
esac
