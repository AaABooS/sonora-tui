#!/bin/sh
set -eu
for dependency in python3 mpv ffmpeg; do
    command -v "$dependency" >/dev/null 2>&1 || {
        printf 'Install %s first.\n' "$dependency" >&2
        exit 1
    }
done
source_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
app_dir="$HOME/.local/share/sonora"
bin_dir="$HOME/.local/bin"
launcher="$bin_dir/sonora"
if [ -e "$launcher" ] && ! grep -Fq '# Sonora repository launcher' "$launcher"; then
    printf 'A different sonora command already exists. It was left intact.\n' >&2
    exit 1
fi
mkdir -p "$app_dir" "$bin_dir"
install -m 0644 "$source_dir/sonora.py" "$source_dir/audio.py" "$source_dir/artwork.py" "$app_dir/"
if command -v rustc >/dev/null 2>&1 && command -v cc >/dev/null 2>&1; then
    rustc --edition 2021 -O --crate-type cdylib "$source_dir/spectrum.rs" -o "$app_dir/spectrum.so.$$"
    mv "$app_dir/spectrum.so.$$" "$app_dir/spectrum.so"
fi
cat > "$launcher" <<'LAUNCHER'
#!/bin/sh
# Sonora repository launcher
exec python3 "$HOME/.local/share/sonora/sonora.py" "$@"
LAUNCHER
chmod 0755 "$launcher"
printf 'Installed. Run sonora in the folder you want to play.\n'
case ":$PATH:" in
    *":$bin_dir:"*) ;;
    *) printf 'For this shell: export PATH="$HOME/.local/bin:$PATH"\n' ;;
esac
