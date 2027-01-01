"""Check local Markdown links and images in the public project overview."""
import re
from pathlib import Path
from urllib.parse import unquote, urlsplit


def main():
    root = Path(__file__).resolve().parents[1]
    missing = []
    for name in ("README.md", "CHANGELOG.md", "CONTRIBUTING.md", "CODE_OF_CONDUCT.md", "SECURITY.md"):
        document = root / name
        for line, text in enumerate(document.read_text(encoding="utf-8").splitlines(), 1):
            for link in re.findall(r"\]\(([^)]+)\)", text):
                target = urlsplit(link)
                if target.scheme or target.netloc or not target.path:
                    continue
                if not (document.parent / unquote(target.path)).exists():
                    missing.append(f"{name}:{line}: missing {link}")
    if missing:
        raise SystemExit("\n".join(missing))


if __name__ == "__main__":
    main()
