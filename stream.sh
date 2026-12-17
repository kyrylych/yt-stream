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

if [ ! -f "$JINGLE_IN" ] || [ ! -f "$JINGLE_OUT" ]; then
  echo "ПОМИЛКА: Не знайдено $JINGLE_IN або $JINGLE_OUT у корені!"
  exit 1
fi

SMALL_LIST="/tmp/radio_small.txt"
BIG_LIST="/tmp/radio_big.txt"
SMALL_POOL="/tmp/radio_small_pool.txt"
PLAYLIST="/tmp/radio_playlist.txt"
rm -f "$SMALL_LIST" "$BIG_LIST" "$SMALL_POOL" "$PLAYLIST"

ABS_MUSIC_DIR=$(cd "$MUSIC_DIR" 2>/dev/null && pwd)
LIMIT_BYTES=$((MAX_SIZE_MB * 1024 * 1024))

for f in "$ABS_MUSIC_DIR"/*.mp3 "$ABS_MUSIC_DIR"/*.MP3; do
  [ -e "$f" ] || continue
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

if [ -s "$SMALL_LIST" ]; then
  for i in 1 2 3 4 5; do
    shuf "$SMALL_LIST" >> "$SMALL_POOL"
  done

  if [ -s "$BIG_LIST" ]; then
    POS=$(shuf -i 4-12 -n 1)
    BIG_TRACK=$(shuf "$BIG_LIST" | head -n 1)

    head -n "$POS" "$SMALL_POOL" > "$PLAYLIST"
    printf "%s\n" "$BIG_TRACK" >> "$PLAYLIST"
    tail -n +"$((POS + 1))" "$SMALL_POOL" >> "$PLAYLIST"
  else
    cp "$SMALL_POOL" "$PLAYLIST"
  fi
else
  shuf "$BIG_LIST" > "$PLAYLIST"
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

FADE_START=$((DURATION - FADE_DUR))

AUDIO_FILTER="[1:a]aresample=44100,aformat=channel_layouts=stereo,asetpts=PTS-STARTPTS[jin]; \
[2:a]aresample=44100,aformat=channel_layouts=stereo,atrim=0:${DURATION},asetpts=PTS-STARTPTS,afade=t=out:st=${FADE_START}:d=${FADE_DUR}[mus]; \
[3:a]aresample=44100,aformat=channel_layouts=stereo,asetpts=PTS-STARTPTS[jout]; \
[jin][mus][jout]concat=n=3:v=0:a=1[outa]"

if [ -f "$COVER" ]; then
  ffmpeg -hide_banner -loglevel error -threads 2 \
    $RE_FLAG -loop 1 -r 1 -i "$COVER" \
    -vn -i "$JINGLE_IN" \
    -vn -f concat -safe 0 -i "$PLAYLIST" \
    -vn -i "$JINGLE_OUT" \
    -filter_complex "$AUDIO_FILTER" \
    -map 0:v -map "[outa]" \
    -shortest \
    -vf "scale=640:360,format=yuv420p" \
    -vcodec libx264 -preset ultrafast -tune stillimage \
    -b:v 250k -maxrate 250k -bufsize 500k -g 2 \
    -acodec aac -b:a 160k -ar 44100 \
    -f "$OUT_FORMAT" "$OUT_TARGET"
else
  ffmpeg -hide_banner -loglevel error -threads 2 \
    -f lavfi $RE_FLAG -i color=c=black:s=640x360:r=1 \
    -vn -i "$JINGLE_IN" \
    -vn -f concat -safe 0 -i "$PLAYLIST" \
    -vn -i "$JINGLE_OUT" \
    -filter_complex "$AUDIO_FILTER" \
    -map 0:v -map "[outa]" \
    -shortest \
    -pix_fmt yuv420p \
    -vcodec libx264 -preset ultrafast -tune stillimage \
    -b:v 250k -maxrate 250k -bufsize 500k -g 2 \
    -acodec aac -b:a 160k -ar 44100 \
    -f "$OUT_FORMAT" "$OUT_TARGET"
fi
