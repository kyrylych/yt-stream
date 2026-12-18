#!/usr/bin/env bash
set -euo pipefail

# Перевірка наявності ключа трансляції
if [ -z "${STREAM_KEY:-}" ]; then
  echo "Помилка: змінна середовища STREAM_KEY не задана."
  exit 1
fi

RTMP_URL="rtmp://youtube.com{STREAM_KEY}"
MUSIC_DIR="./music"
COVER_IMG="./cover.jpg"
WORK_DIR="/tmp/yt_stream_247"

mkdir -p "$WORK_DIR"

# Обмеження тривалості роботи одного воркфлоу (5 годин 40 хвилин = 20400 сек),
# щоб коректно завершитися до 6-годинного ліміту GitHub Actions
MAX_RUNTIME=20400
START_TIME=$(date +%s)

echo "=== Запуск цілодобової трансляції (WAV + єдиний -re) ==="

while true; do
  CURRENT_TIME=$(date +%s)
  ELAPSED=$((CURRENT_TIME - START_TIME))

  if [ "$ELAPSED" -ge "$MAX_RUNTIME" ]; then
    echo "Досягнуто ліміт часу сесії ($MAX_RUNTIME сек). Завершення для перезапуску воркфлоу..."
    break
  fi

  PLAYLIST="$WORK_DIR/playlist.txt"
  BLOCK_WAV="$WORK_DIR/current_block.wav"

  # 1. Формуємо перемішаний плейлист із усіх MP3-файлів
  find "$MUSIC_DIR" -type f -iname "*.mp3" | shuf | sed "s/'/'\\\\''/g; s/^/file '/; s/$/'/" > "$PLAYLIST"

  if [ ! -s "$PLAYLIST" ]; then
    echo "Помилка: у папці $MUSIC_DIR не знайдено MP3-файлів."
    exit 1
  fi

  echo "[$(date '+%H:%M:%S')] Збірка нового аудіоблоку у форматі WAV (pcm_s16le)..."

  # 2. Збираємо єдиний нестиснутий WAV-файл (44.1 кГц, стерео) без втрати якості
  ffmpeg -y -hide_banner -loglevel error \
    -f concat -safe 0 -i "$PLAYLIST" \
    -acodec pcm_s16le -ar 44100 -ac 2 \
    "$BLOCK_WAV"

  echo "[$(date '+%H:%M:%S')] Старт трансляції зібраного блоку на YouTube..."

  # 3. Стрімінг: БЕЗ -re перед картинкою, ЛИШЕ ОДИН -re перед WAV-файлом
  ffmpeg -hide_banner -loglevel warning \
    -loop 1 -framerate 1 -i "$COVER_IMG" \
    -re -i "$BLOCK_WAV" \
    -map 0:v:0 -map 1:a:0 \
    -c:v libx264 -preset ultrafast -tune stillimage -pix_fmt yuv420p \
    -r 30 -g 60 -keyint_min 60 \
    -b:v 1500k -maxrate 1500k -bufsize 3000k \
    -c:a aac -b:a 128k -ar 44100 \
    -f flv "$RTMP_URL" || echo "[$(date '+%H:%M:%S')] Потік перервався, переходимо до наступного циклу..."

  # Очищуємо тимчасовий WAV перед наступним колом
  rm -f "$BLOCK_WAV"
  sleep 2
done
