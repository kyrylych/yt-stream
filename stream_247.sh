#!/bin/bash
set -u
export LC_ALL=C.UTF-8

# ================= НАЛАШТУВАННЯ =================
REPO="kyrylych/yt-stream"
RELEASE_TAG="music-v1"
ZIP_FILE="music.zip"

MUSIC_DIR="./music"
WORK_DIR="./work_audio"
WAV_DIR="$WORK_DIR/wav"
PLAYLIST_TXT="$WORK_DIR/playlist.txt"
FINAL_WAV="$WORK_DIR/final_stream.wav"
COVER_IMG="cover.jpg"

DURATION=19800          # Тривалість сесії: 5.5 годин (сек)
FADE_OUT_SEC=5          # Плавне затухання наприкінці сесії (сек)
LEAD_TIME=180           # За скільки секунд до кінця викликати наступну сесію (3 хв)
MAX_TRACKS=75           # Ліміт треків у монолітному WAV
LARGE_SIZE_BYTES=$((15 * 1024 * 1024)) # Поріг великого файлу: 15 МБ

STREAM_KEY=${STREAM_KEY:-""}
TARGET_START=${TARGET_START:-0}

# Прапорець, щоб уникнути подвійного запуску наступної сесії
NEXT_TRIGGERED=0
RELAY_PID=""

# Аварійна функція: якщо скрипт впаде або ffmpeg перерветься раніше часу —
# негайно запускаємо нову сесію без очікування
cleanup_and_rescue() {
    if [ -n "$RELAY_PID" ]; then
        kill "$RELAY_PID" 2>/dev/null || true
    fi
    if [ "$NEXT_TRIGGERED" -eq 0 ]; then
        NEXT_TRIGGERED=1
        echo "[УВАГА] Дострокове завершення! Негайно запускаємо резервну сесію..."
        gh workflow run stream-247.yml -R "$REPO" -f target_start="0" || true
    fi
}

# Миттєва перевірка наявності ключа трансляції до початку важких операцій
if [ -z "$STREAM_KEY" ]; then
    echo "[КРИТИЧНА ПОМИЛКА] Змінна STREAM_KEY порожня! Перевірте секрети STREAM_KEY_247 або YOUTUBE_KEY."
    exit 1
fi

trap cleanup_and_rescue EXIT

mkdir -p "$MUSIC_DIR" "$WAV_DIR"

# ================= 1. ЗАВАНТАЖЕННЯ РЕПЕРТУАРУ =================
echo "=== 1. Завантаження $ZIP_FILE з релізу $RELEASE_TAG ==="
if gh release download "$RELEASE_TAG" -R "$REPO" -p "$ZIP_FILE" -D "$WORK_DIR" --clobber; then
    echo "Розпаковуємо архів поверх $MUSIC_DIR..."
    unzip -q -o -j "$WORK_DIR/$ZIP_FILE" -d "$MUSIC_DIR"
    rm -f "$WORK_DIR/$ZIP_FILE"
else
    echo "Попередження: не вдалося завантажити $ZIP_FILE. Працюємо з наявними файлами в $MUSIC_DIR."
fi

# ================= 2. СОРТУВАННЯ ФАЙЛІВ =================
echo "=== 2. Сканування та сортування аудіофайлів ==="
mapfile -d '' ALL_FILES < <(find "$MUSIC_DIR" -type f \( -iname "*.mp3" -o -iname "*.wav" -o -iname "*.m4a" -o -iname "*.ogg" -o -iname "*.flac" \) -print0)

if [ ${#ALL_FILES[@]} -eq 0 ]; then
    echo "Помилка: у теці $MUSIC_DIR не знайдено аудіофайлів!"
    exit 1
fi

JINGLES=()
LARGE_FILES=()
SONGS=()

for f in "${ALL_FILES[@]}"; do
    fname=$(basename "$f")
    fname_lower="${fname,,}"
    fsize=$(stat -c%s "$f")

    if [[ "$fname_lower" == *"джингл"* || "$fname_lower" == *"jingle"* || "$fname" == *"Джингл"* || "$fname" == *"ДЖИНГЛ"* ]]; then
        JINGLES+=("$f")
    elif [ "$fsize" -gt "$LARGE_SIZE_BYTES" ]; then
        LARGE_FILES+=("$f")
    else
        SONGS+=("$f")
    fi
done

echo "Знайдено: джинглів=${#JINGLES[@]}, великих файлів (>15МБ)=${#LARGE_FILES[@]}, пісень=${#SONGS[@]}"

# Безпечне перемішування масивів із кирилицею та пробілами
shuf_array() {
    local -n arr=$1
    if [ ${#arr[@]} -gt 1 ]; then
        mapfile -d '' arr < <(printf "%s\0" "${arr[@]}" | shuf -z)
    fi
}
shuf_array JINGLES
shuf_array SONGS

# Обираємо 1 великий файл за чергою (прив'язка до номера сесії, щоб не повторювалися поспіль)
SELECTED_LARGE=""
if [ ${#LARGE_FILES[@]} -gt 0 ]; then
    mapfile -d '' LARGE_FILES < <(printf "%s\0" "${LARGE_FILES[@]}" | sort -z)
    SLOT_INDEX=$(( ($(date +%s) / DURATION) % ${#LARGE_FILES[@]} ))
    SELECTED_LARGE="${LARGE_FILES[$SLOT_INDEX]}"
    echo "Обрано великий файл на цю сесію: $(basename "$SELECTED_LARGE")"
fi

# ================= 3. ФОРМУВАННЯ ПЛЕЙЛИСТА (ДО 75 ТРЕКІВ) =================
QUEUE=()

# Старт із джингла
if [ ${#JINGLES[@]} -gt 0 ]; then
    QUEUE+=("${JINGLES[0]}")
fi

SONG_IDX=0
JINGLE_IDX=1
LARGE_INSERTED=0

while [ ${#QUEUE[@]} -lt "$MAX_TRACKS" ] && [ ${#SONGS[@]} -gt 0 ]; do
    # Додаємо пісню (по колу, якщо пісень менше 75)
    QUEUE+=("${SONGS[$((SONG_IDX % ${#SONGS[@]}))]}")
    SONG_IDX=$((SONG_IDX + 1))

    # Після 4-ї пісні вставляємо 1 великий файл (духовну науку / радіовиставу)
    if [ "$SONG_IDX" -eq 4 ] && [ -n "$SELECTED_LARGE" ] && [ "$LARGE_INSERTED" -eq 0 ] && [ ${#QUEUE[@]} -lt "$MAX_TRACKS" ]; then
        if [ ${#JINGLES[@]} -gt 0 ]; then
            QUEUE+=("${JINGLES[$((JINGLE_IDX % ${#JINGLES[@]}))]}")
            JINGLE_IDX=$((JINGLE_IDX + 1))
        fi
        QUEUE+=("$SELECTED_LARGE")
        LARGE_INSERTED=1
    fi

    # Кожні 5 пісень вставляємо джингл
    if [ $((SONG_IDX % 5)) -eq 0 ] && [ ${#JINGLES[@]} -gt 0 ] && [ ${#QUEUE[@]} -lt "$MAX_TRACKS" ]; then
        QUEUE+=("${JINGLES[$((JINGLE_IDX % ${#JINGLES[@]}))]}")
        JINGLE_IDX=$((JINGLE_IDX + 1))
    fi
done

# ================= 4. ШВИДКЕ ВИРІВНЮВАННЯ ГУЧНОСТІ ТА ЗБІРКА МОНОЛІТНОГО WAV =================
echo "=== 4. Конвертація та вирівнювання гучності (${#QUEUE[@]} треків) ==="
> "$PLAYLIST_TXT"
IDX=0

for track in "${QUEUE[@]}"; do
    IDX=$((IDX + 1))
    OUT_WAV="$WAV_DIR/$(printf "%03d" $IDX).wav"
    fname=$(basename "$track")
    fname_lower="${fname,,}"

    if [[ "$fname_lower" == *"джингл"* || "$fname_lower" == *"jingle"* || "$fname" == *"Джингл"* || "$fname" == *"ДЖИНГЛ"* ]]; then
        # Джингл: швидке вирівнювання гучності dynaudnorm без додаткової тиші
        ffmpeg -y -v error -i "$track" -af "dynaudnorm=p=0.9:s=5" -ar 44100 -ac 2 -c:a pcm_s16le "$OUT_WAV" || {
            echo "Пропущено пошкоджений джингл: $track"
            rm -f "$OUT_WAV"
            continue
        }
    else
        # Звичайний трек або наука: швидке вирівнювання dynaudnorm + 1 сек тиші в кінці
        ffmpeg -y -v error -i "$track" -af "dynaudnorm=p=0.9:s=5,apad=pad_dur=1" -ar 44100 -ac 2 -c:a pcm_s16le "$OUT_WAV" || {
            echo "Пропущено пошкоджений файл: $track"
            rm -f "$OUT_WAV"
            continue
        }
    fi

    if [ -f "$OUT_WAV" ]; then
        echo "file 'wav/$(printf "%03d" $IDX).wav'" >> "$PLAYLIST_TXT"
    fi
done

echo "Збираємо монолітний WAV-блок (-rf64 auto)..."
ffmpeg -y -v error -f concat -safe 0 -i "$PLAYLIST_TXT" -rf64 auto -c copy "$FINAL_WAV"

# Очищаємо проміжні WAV для економії місця на диску раннера
rm -rf "$WAV_DIR"

# ================= 5. СИНХРОНІЗАЦІЯ ЕСТАФЕТИ =================
NOW=$(date +%s)
if [ "$TARGET_START" -gt "$NOW" ]; then
    WAIT_SEC=$((TARGET_START - NOW))
    echo "=== Підготовка завершена. Очікуємо стик із попередньою сесією: ${WAIT_SEC} сек ==="
    sleep "$WAIT_SEC"
fi

# ================= 6. ЗАПУСК НАСТУПНОЇ СЕСІЇ З ВИПЕРЕДЖЕННЯМ =================
ACTUAL_START=$(date +%s)
NEXT_TARGET=$((ACTUAL_START + DURATION + 1))
TRIGGER_DELAY=$((DURATION - LEAD_TIME))

(
    sleep "$TRIGGER_DELAY"
    echo "[ЕСТАФЕТА] Запускаємо підготовку наступної сесії (плановий старт: $NEXT_TARGET)..."
    if ! gh workflow run stream-247.yml -R "$REPO" -f target_start="$NEXT_TARGET"; then
        echo "[ЕСТАФЕТА] Повторна спроба запуску через 10 сек..."
        sleep 10
        gh workflow run stream-247.yml -R "$REPO" -f target_start="$NEXT_TARGET" || true
    fi
) &
RELAY_PID=$!

# Позначаємо, що штатний таймер естафети вже заведено
NEXT_TRIGGERED=1

# ================= 7. ОТРИМАННЯ IP YOUTUBE ТА ТРАНСЛЯЦІЯ =================
YT_IP=$(ping -c 1 -W 3 a.rtmp.youtube.com | grep -oE '[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}' | head -n 1)
if [ -n "$YT_IP" ]; then
    RTMP_URL="rtmp://$YT_IP/live2/$STREAM_KEY"
    echo "Резолвінг RTMP через IP: $YT_IP"
else
    RTMP_URL="rtmp://a.rtmp.youtube.com/live2/$STREAM_KEY"
    echo "Попередження: не вдалося отримати IP через ping, використовуємо домен."
fi

FADE_START=$((DURATION - FADE_OUT_SEC))
echo "=== 7. Старт ефіру на $DURATION сек (затухання на ${FADE_START}-й сек) ==="

ffmpeg -re \
    -loop 1 -framerate 2 -i "$COVER_IMG" \
    -stream_loop -1 -i "$FINAL_WAV" \
    -t "$DURATION" \
    -af "afade=t=out:st=${FADE_START}:d=${FADE_OUT_SEC}" \
    -c:v libx264 -preset ultrafast -tune stillimage -pix_fmt yuv420p -g 4 -b:v 400k \
    -c:a aac -b:a 192k -ar 44100 \
    -f flv "$RTMP_URL"

FFMPEG_EXIT=$?
echo "=== Трансляцію завершено з кодом: $FFMPEG_EXIT ==="

# Якщо ffmpeg обірвався раніше ніж за LEAD_TIME до кінця — вбиваємо таймер і запускаємо заміну одразу
ELAPSED=$(( $(date +%s) - ACTUAL_START ))
if [ "$ELAPSED" -lt "$TRIGGER_DELAY" ]; then
    echo "[АВАРІЯ] Ефір тривав лише ${ELAPSED} сек (менше запланованого). Негайний перезапуск!"
    kill "$RELAY_PID" 2>/dev/null || true
    gh workflow run stream-247.yml -R "$REPO" -f target_start="0" || true
fi

# Знімаємо аварійний trap перед штатним виходом
trap - EXIT
exit 0
