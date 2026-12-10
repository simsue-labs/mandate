"""Record a short walkthrough of the live app for the entry video."""
import time
from pathlib import Path

from playwright.sync_api import sync_playwright

URL = "https://simsue-labs.github.io/mandate/"
OUT = Path(__file__).resolve().parent / "raw"
OUT.mkdir(exist_ok=True)


def main() -> None:
    with sync_playwright() as p:
        browser = p.chromium.launch()
        ctx = browser.new_context(
            viewport={"width": 1440, "height": 900},
            record_video_dir=str(OUT),
            record_video_size={"width": 1440, "height": 900},
        )
        page = ctx.new_page()
        page.goto(URL)
        page.wait_for_timeout(4500)  # overview, audit runs

        page.mouse.wheel(0, 260)
        page.wait_for_timeout(2600)
        page.mouse.wheel(0, -260)
        page.wait_for_timeout(800)

        page.click('button[data-view="decision"]')
        page.wait_for_timeout(3200)
        page.mouse.wheel(0, 220)
        page.wait_for_timeout(2600)

        page.click('button[data-view="audit"]')
        page.wait_for_timeout(4200)
        page.mouse.wheel(0, 260)
        page.wait_for_timeout(3000)

        page.click('button[data-view="record"]')
        page.wait_for_timeout(3600)

        page.click('button[data-view="mandate"]')
        page.wait_for_timeout(3200)

        page.click('button[data-view="overview"]')
        page.wait_for_timeout(2600)

        ctx.close()
        browser.close()
    for f in OUT.glob("*.webm"):
        print(f)


if __name__ == "__main__":
    main()
