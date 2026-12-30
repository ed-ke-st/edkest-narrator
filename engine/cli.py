"""Generate from local files using the same engine as the desktop app."""
from pathlib import Path
import argparse, os, sys, time
import narrator as n
import render


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("chapters", type=Path, nargs="+", help="UTF-8 chapter files in reading order")
    parser.add_argument("--voice", type=Path, required=True, help="Local voice recording")
    parser.add_argument("--transcript", type=Path, required=True, help="Exact spoken text as UTF-8")
    parser.add_argument("--lang", choices=n.LANG, default="en")
    parser.add_argument("--take", type=int, default=1)
    parser.add_argument("--pace", type=float, default=1)
    parser.add_argument("--pause", type=float, default=.45)
    parser.add_argument("--title", default=None)
    args = parser.parse_args()
    for key, low, high in (("take", 1, 99), ("pace", .75, 1.25), ("pause", 0, 2)):
        if not low <= getattr(args, key) <= high:
            parser.error(f"--{key} must be between {low} and {high}")
    os.umask(0o077)
    voice = args.voice.resolve(strict=True)
    name = n.digest(voice.read_bytes())
    folder = render.LOCAL / "Voices"
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / (name + ".wav")
    if not path.exists():
        temp = folder / f"{name}-{os.getpid()}.part.wav"
        try:
            n.ffmpeg("-protocol_whitelist", "file,pipe", "-i", voice, "-vn", "-t", "31",
                     "-ac", "1", "-ar", n.RATE, "-c:a", "pcm_s16le", temp)
            audio = n.read_wav(temp)
            if not 3 <= len(audio) / n.RATE <= 30.05:
                raise ValueError("Use 3–30 seconds of reference audio.")
            temp.replace(path)
        finally:
            temp.unlink(missing_ok=True)
    render.execute(dict(id=str(time.time_ns()//1000000), title=args.title or args.chapters[0].stem,
                        mode="book" if len(args.chapters)>1 else "chapter", voice=name,
                        transcript=args.transcript.read_text(encoding="utf-8-sig"),
                        lang=args.lang, pace=args.pace, take=args.take, pause=args.pause,
                        texts=[p.read_text(encoding="utf-8-sig") for p in args.chapters]))
    print(f"Output directory: {render.OUT}", file=sys.stderr)


if __name__ == "__main__":
    main()
