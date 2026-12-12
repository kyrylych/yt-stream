#!/bin/sh
KEY="${STREAM_KEY:-}"
DURATION="7200"
FADE_DUR="5"
MUSIC_DIR="./music"
COVER="./cover.jpg"
JINGLE_IN="./jingle_in.mp3"
JINGLE_OUT="./jingle_out.mp3"

if pgrep -x "ffmpeg" > /dev/null; then
  echo "Ефір уже триває!"
  exit 0
fi

if [ -z "$KEY" ]; then
  echo "ПОМИЛКА: Не передано ключ YouTube!"
  exit 1
fi

if [ ! -f "$JINGLE_IN" ] || [ ! -f "$JINGLE_OUT" ]; then
  echo "ПОМИЛКА: Не знайдено $JINGLE_IN або $JINGLE_OUT у корені!"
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

# Визначаємо тривалість jingle_out.mp3 та момент початку 5-секундного затухання
JOUT_LEN=$(ffprobe -v error -show_entries format=duration -of default=noprint_wrappers=1:nokey=1 "$JINGLE_OUT")
FADE_START=$(awk -v len="$JOUT_LEN" -v fade="$FADE_DUR" 'BEGIN { s = len - fade; print (s > 0 ? s : 0) }')

# Аудіофільтр:
# [1:a] - jingle_in без змін
# [2:a] - музика рівно 7200 секунд без затухання
# [3:a] - jingle_out із плавним затуханням на останніх 5 секундах
AUDIO_FILTER="[1:a]aresample=44100,aformat=channel_layouts=stereo[jin]; \
[2:a]aresample=44100,aformat=channel_layouts=stereo,atrim=0:${DURATION},asetpts=PTS-STARTPTS[mus]; \
[3:a]aresample=44100,aformat=channel_layouts=stereo,afade=t=out:st=${FADE_START}:d=${FADE_DUR}[jout]; \
[jin][mus][jout]concat=n=3:v=0:a=1[outa]"

if [ -f "$COVER" ]; then
  ffmpeg -hide_banner -loglevel error -threads 2 \
    -re -loop 1 -r 1 -i "$COVER" \
    -re -i "$JINGLE_IN" \
    -re -f concat -safe 0 -stream_loop -1 -i "$PLAYLIST" \
    -re -i "$JINGLE_OUT" \
    -filter_complex "$AUDIO_FILTER" \
    -map 0:v -map "[outa]" \
    -shortest \
    -vf "scale=640:360,format=yuv420p" \
    -vcodec libx264 -preset ultrafast -tune stillimage \
    -b:v 250k -maxrate 250k -bufsize 500k -g 2 \
    -acodec aac -b:a 160k -ar 44100 \
    -f flv "$URL"
else
  ffmpeg -hide_banner -loglevel error -threads 2 \
    -f lavfi -re -i color=c=black:s=640x360:r=1 \
    -re -i "$JINGLE_IN" \
    -re -f concat -safe 0 -stream_loop -1 -i "$PLAYLIST" \
    -re -i "$JINGLE_OUT" \
    -filter_complex "$AUDIO_FILTER" \
    -map 0:v -map "[outa]" \
    -shortest \
    -pix_fmt yuv420p \
    -vcodec libx264 -preset ultrafast -tune stillimage \
    -b:v 250k -maxrate 250k -bufsize 500k -g 2 \
    -acodec aac -b:a 160k -ar 44100 \
    -f flv "$URL"
fi
