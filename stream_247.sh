#!/bin/sh

# Фіксуємо точний час старту всього скрипту для захисту від 6-годинного ліміту GitHub Actions
SCRIPT_START_TS=$(date +%s)

MUSIC_DIR="./music"
COVER="./cover.jpg"
JINGLE_IN="./jingle_in.mp3"

# Налаштування релізу для завантаження музики
GH_USER="kyrylych"
GH_REPO="yt-stream"
RELEASE_TAG="music-v1"
ARCHIVE_NAME="music.zip"

# Загальний ліміт роботи раннера: 5.5 годин (19800 сек) від моменту старту скрипту
TOTAL_RUNNER_SEC="19800"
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

echo "0. Завантаження архіву музики з GitHub Releases..."
mkdir -p "$MUSIC_DIR"
RELEASE_URL="https://${GH_USER:+github.com}/${GH_USER}/${GH_REPO}/releases/download/${RELEASE_TAG}/${ARCHIVE_NAME}"

if curl -fL -sS -o "$WORK_DIR/$ARCHIVE_NAME" "$RELEASE_URL"; then
  unzip -q -o -j "$WORK_DIR/$ARCHIVE_NAME" -d "$MUSIC_DIR/"
  rm -f "$WORK_DIR/$ARCHIVE_NAME"
else
  echo "ПОМИЛКА: Не вдалося завантажити архів із $RELEASE_URL"
  exit 1
fi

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

# Чисте декодування в WAV 44100 Hz стерео БЕЗ async=1 (прибирає "булькання")
IDX=0
DISK_FULL_STOP=0

add_normalized_track() {
  [ "$DISK_FULL_STOP" -eq 1 ] && return
  SRC_FILE="$1"
  [ -f "$SRC_FILE" ] || return

  # Перевірка вільного місця на диску (залишаємо буфер щонайменше 4.2 ГБ для склейки radio_block.wav)
  AVAIL_KB=$(df -Pk "$WORK_DIR" | awk 'NR==2 {print $4}')
  if [ -n "$AVAIL_KB" ] && [ "$AVAIL_KB" -lt 4400000 ]; then
    echo "УВАГА: Вільного місця менше 4.2 ГБ. Зупиняємо додавання нових треків для безпечної збірки."
    DISK_FULL_STOP=1
    return
  fi

  IDX=$((IDX + 1))
  OUT_FILE="$WORK_DIR/norm/track_${IDX}.wav"

  # Додаємо 1 секунду тиші в кінці до всього, крім джинглів
  if basename "$SRC_FILE" | grep -qiE "джингл|jingle"; then
    AFILTER="anull"
  else
    AFILTER="apad=pad_dur=1"
  fi

  if ffmpeg -nostdin -y -v error -err_detect ignore_err -i "$SRC_FILE" \
    -vn -af "$AFILTER" -ar 44100 -ac 2 -c:a pcm_s16le "$OUT_FILE"; then
    printf "file '%s'\n" "$OUT_FILE" >> "$FINAL_PLAYLIST"
  else
    echo "Пропущено пошкоджений файл: $SRC_FILE"
  fi
}

echo "2. Формування та нормалізація плейлиста..."

if [ -f "$JINGLE_IN" ]; then
  add_normalized_track "$JINGLE_IN"
fi

# Вибір великого файлу (>15 МБ) строго по черзі за 5.5-годинними слотами без повторів
SELECTED_BIG_TRACK=""
if [ -s "$BIG_LIST" ]; then
  BIG_SORTED="$WORK_DIR/big_sorted.txt"
  LC_ALL=C sort "$BIG_LIST" > "$BIG_SORTED"
  BIG_COUNT=$(wc -l < "$BIG_SORTED")
  if [ "$BIG_COUNT" -gt 0 ]; then
    SLOT_NUM=$((SCRIPT_START_TS / TOTAL_RUNNER_SEC))
    LINE_NUM=$(( (SLOT_NUM % BIG_COUNT) + 1 ))
    SELECTED_BIG_TRACK=$(sed -n "${LINE_NUM}p" "$BIG_SORTED")
    echo "Обрано великий файл за чергою ($LINE_NUM з $BIG_COUNT): $(basename "$SELECTED_BIG_TRACK")"
  fi
fi

POOL_FILE="$WORK_DIR/pool.txt"
if [ -s "$SMALL_LIST" ]; then
  for i in 1 2 3 4 5 6 7; do
    shuf "$SMALL_LIST" >> "$POOL_FILE"
  done
else
  for i in 1 2 3 4 5 6 7; do
    shuf "$BIG_LIST" >> "$POOL_FILE"
  done
fi

BIG_POS=$(shuf -i 5-10 -n 1)
BIG_ADDED=0
COUNT=0

while IFS= read -r TRACK_PATH; do
  [ "$DISK_FULL_STOP" -eq 1 ] && break
  COUNT=$((COUNT + 1))
  add_normalized_track "$TRACK_PATH"

  if [ "$BIG_ADDED" -eq 0 ] && [ "$COUNT" -eq "$BIG_POS" ] && [ -n "$SELECTED_BIG_TRACK" ]; then
    add_normalized_track "$SELECTED_BIG_TRACK"
    BIG_ADDED=1
  fi

  if [ -s "$JINGLES_LIST" ] && [ $((COUNT % 7)) -eq 0 ]; then
    RAND_JINGLE=$(shuf "$JINGLES_LIST" | head -n 1)
    add_normalized_track "$RAND_JINGLE"
  fi

  # Збираємо до 75 треків (~5.5 годин), щоб уникнути повтору великого файлу в межах блоку
  [ "$IDX" -ge 75 ] && break
done < "$POOL_FILE"

echo "3. Збірка єдиного монолітного WAV-файлу блоку (треків у блоці: $IDX)..."
ffmpeg -nostdin -y -v error -f concat -safe 0 -i "$FINAL_PLAYLIST" -c copy "$BLOCK_AUDIO"

# Видаляємо проміжні WAV та вихідні MP3 на раннері, оскільки монолітний WAV вже зібрано
rm -rf "$WORK_DIR/norm" "$MUSIC_DIR"

if [ ! -s "$BLOCK_AUDIO" ]; then
  echo "ПОМИЛКА: Не вдалося зібрати фінальний аудіофайл блоку!"
  exit 1
fi

PREP_SEC=$(( $(date +%s) - SCRIPT_START_TS ))
echo "4. Підготовка зайняла ${PREP_SEC} сек. Запуск ефіру з автоперепідключенням (YouTube 24/7)..."

YT_SUB="a.rtmp"
YT_DOMAIN="youtube.com"
YT_HOST="${YT_SUB}.${YT_DOMAIN}"
END_TS=$((SCRIPT_START_TS + TOTAL_RUNNER_SEC))

while true; do
  NOW_TS=$(date +%s)
  REMAINING=$((END_TS - NOW_TS))

  if [ "$REMAINING" -le 15 ]; then
    echo "Планове завершення 5.5-годинного блоку."
    break
  fi

  FADE_AT=$((REMAINING - FADE_LEN))
  [ "$FADE_AT" -lt 1 ] && FADE_AT=1

  echo "[$(date '+%H:%M:%S')] Підключення до YouTube RTMP (залишилось ${REMAINING} сек)..."

  # Легке відео (-r 5 -g 10 -b:v 400k) + якісне аудіо 192k без навантаження на CPU
  ffmpeg -nostdin -hide_banner -loglevel warning -threads 2 \
    -loop 1 -framerate 5 -i "$COVER" \
    -re -stream_loop -1 -i "$BLOCK_AUDIO" \
    -map 0:v -map 1:a \
    -t "$REMAINING" \
    -vf "scale=640:360,format=yuv420p" \
    -af "afade=t=out:st=${FADE_AT}:d=${FADE_LEN}" \
    -c:v libx264 -preset ultrafast -tune stillimage -r 5 -g 10 \
    -b:v 400k -maxrate 400k -bufsize 800k \
    -c:a aac -b:a 192k -ar 44100 \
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
