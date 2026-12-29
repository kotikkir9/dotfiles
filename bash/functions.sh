install-starship() { 
    curl -sS https://starship.rs/install.sh | sh 
}

explorer() {
    # nohup dolphin "${1:-.}" >/dev/null 2>&1 &
    nohup pcmanfm "${1:-.}" >/dev/null 2>&1 &
}

if command -v yazi>/dev/null 2>&1; then
    function y() {
        local tmp="$(mktemp -t "yazi-cwd.XXXXXX")" cwd
        command yazi "$@" --cwd-file="$tmp"
        IFS= read -r -d '' cwd < "$tmp"
        [ "$cwd" != "$PWD" ] && [ -d "$cwd" ] && builtin cd -- "$cwd"
        command rm -f -- "$tmp"
    }
fi

# # ex - archive extractor
# # usage: ex <file>
ex() {
    if [ -f $1 ] ; then
        case $1 in
            *.tar.bz2)   tar xjf $1   ;;
            *.tar.gz)    tar xzf $1   ;;
            *.bz2)       bunzip2 $1   ;;
            *.rar)       unrar x $1     ;;
            *.gz)        gunzip $1    ;;
            *.tar)       tar xf $1    ;;
            *.tbz2)      tar xjf $1   ;;
            *.tgz)       tar xzf $1   ;;
            *.zip)       unzip $1     ;;
            *.Z)         uncompress $1;;
            *.7z)        7z x $1      ;;
            *)           echo "'$1' cannot be extracted via ex()" ;;
        esac
    else
        echo "'$1' is not a valid file"
    fi
}

# Usage: source boomerang.sh && boomerang video.mp4 [output.mp4]
boomerang() (
    SECONDS=0
    input=$(realpath "$1") || exit 1
    [[ -f $input ]] || { echo "not a file: $1" >&2; exit 1; }
    base=${input##*/}
    output=${2:-"${input%/*}/${base%.*}_boomerang.mp4"}
    [[ $output == /* ]] || output="$PWD/$output"
    [[ ${output##*/} == *.* ]] || output+=.mp4
    [[ -d ${output%/*}/ ]] || { echo "no such folder: ${output%/*}" >&2; exit 1; }
    [[ -e $output ]] && { echo "exists: $output" >&2; exit 1; }

    log() { printf '[boomerang] %s\n' "$*" >&2; }
    probe() {
        ffprobe -v error -select_streams v:0 -of default=nw=1:nk=1 -show_entries "$@"
    }

    ffmpeg=(ffmpeg -nostdin -v error)
    x264=(-c:v libx264 -preset "${PRESET:-medium}")
    lossless=(-c:v libx264 -preset ultrafast -qp 0)

    codec=$(probe stream=codec_name "$input")
    pixfmt=$(probe stream=pix_fmt "$input")
    bitrate=$(probe stream=bit_rate "$input")
    rotation=$(probe stream_side_data=rotation "$input")
    copy=0
    [[ $codec == h264 && $pixfmt == yuv420p && $bitrate =~ ^[0-9]+$ ]] &&
        [[ ${rotation:-0} == 0 ]] && copy=1

    tmp=$(mktemp -d "$PWD/boom.XXXXXX") || exit 1
    trap 'rm -rf "$tmp"' EXIT
    cd "$tmp" || exit 1

    log "splitting into lossless 1-second pieces..."
    "${ffmpeg[@]}" -i "$input" -map 0:v:0 -vf "scale=-2:trunc(ih/2)*2,format=yuv420p" \
        "${lossless[@]}" -force_key_frames "expr:gte(t,n_forced)" \
        -f segment -segment_time 1 -reset_timestamps 1 f%06d.mp4 || exit 1

    pieces=(f*.mp4)
    for (( i = ${#pieces[@]} - 1; i >= 0; i-- )); do
        log "reversing, $((i + 1)) pieces left"
        "${ffmpeg[@]}" -i "${pieces[i]}" -vf reverse "${lossless[@]}" "r${pieces[i]}" || exit 1
        printf "file '%s'\n" "r${pieces[i]}" >> list
    done

    if (( copy )); then
        log "forward half: copying the original"
        "${ffmpeg[@]}" -i "$input" -map 0:v:0 -c copy -bsf:v h264_mp4toannexb fwd.ts || exit 1
        rate=(-b:v "${BITRATE:-$bitrate}")
    else
        log "forward half: cannot copy this source, re-encoding"
        "${ffmpeg[@]}" -i "$input" -map 0:v:0 -vf "scale=-2:trunc(ih/2)*2,format=yuv420p" \
            "${x264[@]}" -crf "${CRF:-18}" fwd.ts || exit 1
        rate=(-crf "${CRF:-18}")
    fi
    printf "file 'fwd.ts'\n" > parts

    # drop the first and last reversed frames: the forward half already has them
    frames=$(probe stream=nb_read_packets -count_packets -f concat list)
    if (( frames > 2 )); then
        trim="trim=start_frame=1:end_frame=$((frames - 1)),setpts=PTS-STARTPTS"
        log "encoding the backward half..."
        # sps-id=1 keeps its H.264 settings separate from the original's
        back=("${ffmpeg[@]}" -f concat -i list -vf "$trim" "${x264[@]}" "${rate[@]}" -x264-params sps-id=1)
        if (( copy )); then
            "${back[@]}" -pass 1 -f null - || exit 1
            "${back[@]}" -pass 2 bwd.ts || exit 1
        else
            "${back[@]}" bwd.ts || exit 1
        fi
        printf "file 'bwd.ts'\n" >> parts
    fi

    log "joining..."
    "${ffmpeg[@]}" -f concat -i parts -c copy -movflags +faststart "$output" || exit 1
    log "done in ${SECONDS}s, size: $(du -h "$input" | cut -f1) -> $(du -h "$output" | cut -f1)"
)

boomerang_simple() {
    local name=${1##*/}
    local out=${2:-"$(dirname "$1")/${name%.*}_boomerang.mp4"}

    ffmpeg -n -v error -stats -i "$1" \
        -filter_complex "[0:v]split[a][b];[b]reverse[r];[a][r]concat=n=2:v=1,scale=trunc(iw/2)*2:trunc(ih/2)*2,format=yuv420p" \
        -an -c:v libx264 -crf "${CRF:-18}" "$out"
}
