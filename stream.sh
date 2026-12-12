#!/bin/sh
KEY="${STREAM_KEY:-}"
DURATION="7200"
MUSIC_DIR="./music"
COVER="./cover.jpg"

if pgrep -x "ffmpeg" > /dev/null; then
  echo "Ефір уже триває!"
  exit 0
fi

if [ -z "$KEY" ]; then
  echo "ПОМИЛКА: Не передано ключ YouTube!"
  exit 1
fi

RAW_LIST="/tmp/radio_raw.txt"
PLAYLIST="/tmp/radio_playlist.txt"
rm -f "$RAW_LIST" "$PLAYLIST"

ABS_MUSIC_DIR=$(cd "$MUSIC_DIR" 2>/dev/null && pwd)
for f in "$ABS_MUSIC_DIR"/*.mp3 "$ABS_MUSIC_DIR"/*.MP3; do
  [ -e "$f" ] && printf "file '%s'\n" "$f" >> "$RAW_LIST"
done

if [ ! -s "$RAW_LIST" ]; then
  echo "ПОМИЛКА: Не знайдено файлів .mp3!"
  exit 1
fi

shuf "$RAW_LIST" > "$PLAYLIST"
URL="rtmp://a.rtmp.youtube.com/live2/$KEY"

if [ -f "$COVER" ]; then
  ffmpeg -hide_banner -loglevel error -threads 2 \
    -re -loop 1 -r 1 -i "$COVER" \
    -re -f concat -safe 0 -stream_loop -1 -i "$PLAYLIST" \
    -t "$DURATION" \
    -vf "scale=640:360,format=yuv420p" \
    -vcodec libx264 -preset ultrafast -tune stillimage \
    -b:v 250k -maxrate 250k -bufsize 500k -g 2 \
    -acodec aac -b:a 160k -ar 44100 \
    -f flv "$URL"
else
  ffmpeg -hide_banner -loglevel error -threads 2 \
    -f lavfi -re -i color=c=black:s=640x360:r=1 \
    -re -f concat -safe 0 -stream_loop -1 -i "$PLAYLIST" \
    -t "$DURATION" \
    -pix_fmt yuv420p \
    -vcodec libx264 -preset ultrafast -tune stillimage \
    -b:v 250k -maxrate 250k -bufsize 500k -g 2 \
    -acodec aac -b:a 160k -ar 44100 \
    -f flv "$URL"
fi
