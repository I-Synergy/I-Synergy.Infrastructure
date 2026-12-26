"""What the scripts for the app stores share."""

import base64
import sys
from pathlib import Path


def b64url(data: bytes) -> str:
    """Base64url-encode *data* and strip trailing padding."""
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def normalize_pem(key_pem: str) -> str:
    """
    Reconstruct a well-formed PEM from key content that may have been mangled
    by CI variable storage (literal \\n escapes, spaces instead of newlines,
    or the entire key on a single line).
    """
    key_pem = key_pem.replace("\\n", "\n")
    begin_marker = "-----BEGIN PRIVATE KEY-----"
    end_marker = "-----END PRIVATE KEY-----"
    start = key_pem.find(begin_marker)
    stop = key_pem.find(end_marker)
    if start == -1 or stop == -1:
        raise ValueError("Key content is missing PEM markers")
    b64 = "".join(key_pem[start + len(begin_marker):stop].split())
    chunks = [b64[i:i + 64] for i in range(0, len(b64), 64)]
    return f"{begin_marker}\n" + "\n".join(chunks) + f"\n{end_marker}\n"


def workspace_path(value: str, label: str) -> Path:
    """An existing path from the command line, which must be inside the current directory."""
    root = Path.cwd().resolve()
    path = (root / value).resolve()
    if not path.is_relative_to(root):
        sys.exit(f"{label} is outside {root}: {value}")
    if not path.exists():
        sys.exit(f"{label} not found: {value}")
    return path


def read_text(path: Path) -> str | None:
    """The text of a file, or None when the file is missing or empty."""
    return path.read_text(encoding="utf-8").strip() or None if path.exists() else None
