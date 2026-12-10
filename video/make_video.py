"""Cut the recorded walkthrough into the entry video: 1440x900 h264 with captions."""
import subprocess
from pathlib import Path

HERE = Path(__file__).resolve().parent
SRC = sorted((HERE / "raw").glob("*.webm"))[0]
OUT = HERE / "mandate-demo.mp4"
FONT = "/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf"

CAPTIONS = [
    (0.3, 4.2, "Mandate — an auditable equity agent on Base"),
    (4.6, 7.4, "Every rebalance starts as a published decision"),
    (7.9, 11.2, "Signals, ranking, target weights"),
    (11.4, 13.6, "30 per name, 10 cash floor, 25 daily turnover"),
    (13.9, 17.7, "The vault stores only keccak256 of that file"),
    (18.0, 20.9, "The browser re-hashes it and compares — PASS"),
    (21.1, 24.3, "Twelve months of the same rules against SPY"),
    (24.6, 27.9, "The agent cannot withdraw, approve or widen its limits"),
    (28.1, 33.4, "simsue-labs.github.io/mandate"),
]

filters = ["scale=1440:900", "fps=30"]
for start, end, text in CAPTIONS:
    safe = text.replace(":", r"\:").replace("'", r"\'").replace("%", r"\%")
    filters.append(
        f"drawtext=fontfile={FONT}:text='{safe}':fontcolor=white:fontsize=34:"
        f"x=(w-text_w)/2:y=h-96:box=1:boxcolor=black@0.62:boxborderw=18:"
        f"enable='between(t,{start},{end})'"
    )

cmd = [
    "ffmpeg", "-y", "-v", "error", "-i", str(SRC),
    "-vf", ",".join(filters),
    "-c:v", "libx264", "-preset", "medium", "-crf", "20", "-pix_fmt", "yuv420p",
    "-movflags", "+faststart", str(OUT),
]
r = subprocess.run(cmd, capture_output=True, text=True)
if r.returncode:
    print(r.stderr[-1500:])
    raise SystemExit(1)
target = HERE.parent / "docs" / "mandate-demo.mp4"
target.write_bytes(OUT.read_bytes())
print(OUT, OUT.stat().st_size, "->", target)
