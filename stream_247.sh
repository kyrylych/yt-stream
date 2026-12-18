#!/bin/sh

MUSIC_DIR="./music"
COVER="./cover.jpg"
JINGLE_IN="./jingle_in.mp3"

# Налаштування 5.5-годинного блоку (19800 секунд)
BLOCK_SEC="19800"
FADE_LEN="5"
MAX_SIZE_MB="15"
LIMIT_BYTES=$((MAX_SIZE_MB * 1024 * 1024))

if [ -z "$STREAM_KEY" ]; then
  echo "ПОМИЛКА: Не передано STREAM_KEY_247!"
  exit 1
fi

if [ ! -f "$COVER" ]; then
  echo "ПОМИЛКА: Не знайдено обкладинку $COVER!"
  exit 1
fi

WORK_DIR="/tmp/radio_247"
rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR/norm"

SMALL_LIST="$WORK_DIR/small.txt"
BIG_LIST="$WORK_DIR/big.txt"
JINGLES_LIST="$WORK_DIR/jingles.txt"
FINAL_PLAYLIST="$WORK_DIR/playlist.txt"
BLOCK_AUDIO="$WORK_DIR/radio_block.wav"

touch "$SMALL_LIST" "$BIG_LIST" "$JINGLES_LIST" "$FINAL_PLAYLIST"

echo "1. Сортування файлів із $MUSIC_DIR..."
for f in "$MUSIC_DIR"/*.mp3 "$MUSIC_DIR"/*.MP3; do
  [ -e "$f" ] || continue
  BASENAME=$(basename "$f")
  if echo "$BASENAME" | grep -qE "[Дд]жингл"; then
    printf "%s\n" "$f" >> "$JINGLES_LIST"
  elif [ "$(wc -c < "$f")" -gt "$LIMIT_BYTES" ]; then
    printf "%s\n" "$f" >> "$BIG_LIST"
  else
    printf "%s\n" "$f" >> "$SMALL_LIST"
  fi
done

if [ ! -s "$SMALL_LIST" ] && [ ! -s "$BIG_LIST" ]; then
  echo "ПОМИЛКА: У теці $MUSIC_DIR не знайдено музичних MP3!"
  exit 1
fi

# Допоміжна функція: безпечна нормалізація MP3 у WAV (-nostdin блокує конфлікти зі знаком + у назвах)
IDX=0
add_normalized_track() {
  SRC_FILE="$1"
  [ -f "$SRC_FILE" ] || return
  IDX=$((IDX + 1))
  OUT_FILE="$WORK_DIR/norm/track_${IDX}.wav"
  if ffmpeg -nostdin -y -v error -err_detect ignore_err -i "$SRC_FILE" \
    -vn -af "aresample=44100:async=1,aformat=channel_layouts=stereo" \
    -c:a pcm_s16le "$OUT_FILE"; then
    printf "file '%s'\n" "$OUT_FILE" >> "$FINAL_PLAYLIST"
  else
    echo "Пропущено пошкоджений файл: $SRC_FILE"
  fi
}

echo "2. Формування та нормалізація плейлиста..."

if [ -f "$JINGLE_IN" ]; then
  add_normalized_track "$JINGLE_IN"
fi

POOL_FILE="$WORK_DIR/pool.txt"
if [ -s "$SMALL_LIST" ]; then
  for i in 1 2 3 4 5 6; do
    shuf "$SMALL_LIST" >> "$POOL_FILE"
  done
else
  for i in 1 2 3 4 5 6; do
    shuf "$BIG_LIST" >> "$POOL_FILE"
  done
fi

BIG_POS=$(shuf -i 5-10 -n 1)
BIG_ADDED=0
COUNT=0

while IFS= read -r TRACK_PATH; do
  COUNT=$((COUNT + 1))
  add_normalized_track "$TRACK_PATH"

  if [ "$BIG_ADDED" -eq 0 ] && [ "$COUNT" -eq "$BIG_POS" ] && [ -s "$BIG_LIST" ]; then
    BIG_TRACK=$(shuf "$BIG_LIST" | head -n 1)
    add_normalized_track "$BIG_TRACK"
    BIG_ADDED=1
  fi

  if [ -s "$JINGLES_LIST" ] && [ $((COUNT % 7)) -eq 0 ]; then
    RAND_JINGLE=$(shuf "$JINGLES_LIST" | head -n 1)
    add_normalized_track "$RAND_JINGLE"
  fi

  [ "$IDX" -ge 110 ] && break
done < "$POOL_FILE"

echo "3. Збірка єдиного монолітного WAV-файлу блоку..."
ffmpeg -nostdin -y -v error -f concat -safe 0 -i "$FINAL_PLAYLIST" -c copy "$BLOCK_AUDIO"

rm -rf "$WORK_DIR/norm"

if [ ! -s "$BLOCK_AUDIO" ]; then
  echo "ПОМИЛКА: Не вдалося зібрати фінальний аудіофайл блоку!"
  exit 1
fi

echo "4. Запуск ефіру на 5.5 годин з автоперепідключенням (YouTube 24/7)..."
YT_HOST="a.rtmp.youtube.com"
START_TS=$(date +%s)
END_TS=$((START_TS + BLOCK_SEC))

while true; do
  NOW_TS=$(date +%s)
  REMAINING=$((END_TS - NOW_TS))

  # Якщо до кінця 5.5-годинного вікна залишилося менше 15 секунд — планово завершуємо сесію
  if [ "$REMAINING" -le 15 ]; then
    echo "Планове завершення 5.5-годинного блоку."
    break
  fi

  FADE_AT=$((REMAINING - FADE_LEN))
  [ "$FADE_AT" -lt 1 ] && FADE_AT=1

  echo "[$(date '+%H:%M:%S')] Підключення до YouTube RTMP (залишилось ${REMAINING} сек)..."

  ffmpeg -nostdin -hide_banner -loglevel warning -threads 2 \
    -loop 1 -framerate 10 -i "$COVER" \
    -re -stream_loop -1 -i "$BLOCK_AUDIO" \
    -map 0:v -map 1:a \
    -t "$REMAINING" \
    -vf "scale=640:360,format=yuv420p" \
    -af "afade=t=out:st=${FADE_AT}:d=${FADE_LEN}" \
    -c:v libx264 -preset ultrafast -tune stillimage -r 10 -g 20 \
    -b:v 600k -maxrate 600k -bufsize 1200k \
    -c:a aac -b:a 160k -ar 44100 \
    -f flv "rtmp://${YT_HOST}/live2/${STREAM_KEY}"

  EXIT_CODE=$?
  NOW_TS=$(date +%s)
  if [ "$NOW_TS" -ge "$((END_TS - 15))" ]; then
    echo "Сесія успішно відпрацювала запланований час."
    break
  fi

  echo "[$(date '+%H:%M:%S')] З'єднання розірвано (код $EXIT_CODE). Повторне підключення через 5 сек..."
  sleep 5
done
