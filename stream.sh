#!/bin/sh
KEY=$(printf "%s" "${STREAM_KEY:-}" | tr -d ' \r\n\t')
TEST_MODE="${TEST_MODE:-false}"
DURATION="7200"
FADE_DUR="5"
MAX_SIZE_MB="15"
MUSIC_DIR="./music"
COVER="./cover.jpg"
JINGLE_IN="./jingle_in.mp3"
JINGLE_OUT="./jingle_out.mp3"

if pgrep -x "ffmpeg" > /dev/null; then
  echo "Ефір уже триває!"
  exit 0
fi

if [ "$TEST_MODE" != "true" ] && [ -z "$KEY" ]; then
  echo "ПОМИЛКА: Не передано ключ YouTube!"
  exit 1
fi

if [ ! -f "$JINGLE_IN" ]; then
  echo "ПОМИЛКА: Не знайдено $JINGLE_IN або $JINGLE_OUT у корені!"
  exit 1
fi

SMALL_LIST="/tmp/radio_small.txt"
BIG_LIST="/tmp/radio_big.txt"
SMALL_POOL="/tmp/radio_small_pool.txt"
PLAYLIST="/tmp/radio_playlist.txt"
rm -f "$SMALL_LIST" "$BIG_LIST" "$SMALL_POOL" "$PLAYLIST"
ffmpeg -y -v error -i "$JINGLE_IN" -ar 44100 -ac 2 -b:a 160k /tmp/jingle_norm.mp3
ABS_MUSIC_DIR=$(cd "$MUSIC_DIR" 2>/dev/null && pwd)
LIMIT_BYTES=$((MAX_SIZE_MB * 1024 * 1024))

for f in "$ABS_MUSIC_DIR"/*.mp3 "$ABS_MUSIC_DIR"/*.MP3; do
  [ -e "$f" ] || continue
  ffprobe -v error -select_streams a:0 -show_entries stream=codec_name "$f" >/dev/null 2>&1 || continue
  FILE_SIZE=$(wc -c < "$f")
  if [ "$FILE_SIZE" -gt "$LIMIT_BYTES" ]; then
    printf "file '%s'\n" "$f" >> "$BIG_LIST"
  else
    printf "file '%s'\n" "$f" >> "$SMALL_LIST"
  fi
done

if [ ! -s "$SMALL_LIST" ] && [ ! -s "$BIG_LIST" ]; then
  echo "ПОМИЛКА: Не знайдено файлів .mp3!"
  exit 1
fi

printf "file '/tmp/jingle_norm.mp3'\n" > "$PLAYLIST"

if [ -s "$SMALL_LIST" ]; then
  for i in 1 2 3 4 5; do
    shuf "$SMALL_LIST" >> "$SMALL_POOL"
  done
  if [ -s "$BIG_LIST" ]; then
    POS=$(shuf -i 4-12 -n 1)
    BIG_TRACK=$(shuf "$BIG_LIST" | head -n 1)
    head -n "$POS" "$SMALL_POOL" >> "$PLAYLIST"
    printf "%s\n" "$BIG_TRACK" >> "$PLAYLIST"
    tail -n +"$((POS + 1))" "$SMALL_POOL" >> "$PLAYLIST"
  else
    cat "$SMALL_POOL" >> "$PLAYLIST"
  fi
else
  shuf "$BIG_LIST" >> "$PLAYLIST"
fi

if [ "$TEST_MODE" = "true" ]; then
  DURATION="30"
  RE_FLAG=""
  OUT_TARGET="test_show.mp4"
  OUT_FORMAT="mp4"
else
  RE_FLAG="-re"
  H="a.rtmp."
  D="youtube.com"
  YT_IP=$(ping -c 1 "${H}${D}" 2>/dev/null | head -n 1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+')
  OUT_TARGET="rtmp://${YT_IP:-142.250.109.134}/live2/$KEY"
  OUT_FORMAT="flv"
fi

LIMIT_SEC="$DURATION"
FADE_LEN="$FADE_DUR"
RATE_OPT="$RE_FLAG"
BG_PIC="$COVER"
LIST_FILE="$PLAYLIST"
FMT="$OUT_FORMAT"
DEST="$OUT_TARGET"

FADE_AT=$((LIMIT_SEC - FADE_LEN))
ffmpeg -hide_banner -loglevel warning -threads 2 \
  $RATE_OPT -loop 1 -r 1 -i "$BG_PIC" \
  $RATE_OPT -fflags +genpts -err_detect ignore_err -f concat -safe 0 -stream_loop -1 -i "$LIST_FILE" \
  -map 0:v -map 1:a \
  -t "$LIMIT_SEC" -vf "scale=640:360,format=yuv420p" \
  -af "aresample=async=1:first_pts=0,aformat=sample_rates=44100:channel_layouts=stereo,afade=t=out:st=${FADE_AT}:d=${FADE_LEN}" \
  -c:v libx264 -preset ultrafast -tune stillimage -b:v 250k -maxrate 250k -bufsize 500k -g 2 \
  -c:a aac -b:a 160k -ar 44100 -f "$FMT" "$DEST"
