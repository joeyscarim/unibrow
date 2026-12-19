#!/usr/bin/env python3
"""Animate Unibrow's Cyclops icon for the README: docs/app-icon.gif.

Over six seconds the cyclops looks left, then right, blinks and twitches its
brow, then loops. The moves and their timing are the ones Stache's icon makes.

The Cyclops only exists as a finished picture (AppIcon-Cyclops), so each frame
is that picture with the moving parts drawn over it: the eye is redrawn from
circles measured off the picture, and the brow is the picture's own, tilted.
The still icons aren't touched.

    python3 scripts/app-icon-gif.py

Needs rsvg-convert (brew install librsvg) and ffmpeg.
"""

import math
import shutil
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ICON = ROOT / "unibrow" / "Resources" / "Assets.xcassets" / "AppIcon-Cyclops.appiconset" / "AppIcon.png"
GIF_OUT = ROOT / "docs" / "app-icon.gif"

SECONDS, FPS, SIZE = 6, 20, 512

# Everything below is in the picture's own 1024 x 1024 space.
SKIN, LASH = "#e0b289", "#3a2111"
IRIS, PUPIL = "#3da85a", "#101828"

# Circles as (center x, center y, radius), fitted to the picture to within a
# tenth of a pixel. The eye's center is below the bottom edge, so only its top
# shows.
EYE = (512, 1110.05, 360.06)
IRIS_AT = (512, 1032.01, 208.83)
PUPIL_AT = (512, 1009.99, 114.83)
GLINT_AT = (560.23, 964.06, 29.83)

# A loose outline around the brow. Everything inside it that isn't brow is
# plain skin, and it stays clear of the moles, the hair and the eye when
# tilted, so the brow can turn without a seam showing.
BROW = "206,383 816,383 816,608 772,631 584,631 584,679 440,679 440,631 250,631 206,608"
BROW_PIVOT = (512, 531.5)

# Stache's eye has a radius of 310. Its moves are scaled up to this bigger eye.
SCALE = EYE[2] / 310


def circle(at, fill):
    return f'<circle cx="{at[0]}" cy="{at[1]}" r="{at[2]}" fill="{fill}"/>'


def eye(look):
    """The eye with its iris moved; look runs from -1 (left) to 1 (right)."""
    # Only the top of the eye shows, so a sideways glance also rides down the curve.
    dx, dy = 96 * SCALE * look, 26 * SCALE * abs(look)
    return f"""
      <g clip-path="url(#eye)">
        <rect x="0" y="700" width="1024" height="324" fill="#fff"/>
        <g transform="translate({dx:.1f} {dy:.1f})">
          {circle(IRIS_AT, IRIS)}
          {circle(PUPIL_AT, PUPIL)}
          {circle(GLINT_AT, "#fff")}
        </g>
      </g>"""


def eyelid(lid):
    """The lid closing over the eye, 0 open to 1 shut: skin with a dark lash
    line, its edge curved like the top of the eye. It comes up from below the
    picture, the way Stache's comes down from above."""
    if lid <= 0:
        return ""
    cx, cy, r = EYE
    # Open, the edge sits below the eye; shut, it runs just inside the eye's
    # top, curving more as it rises so it ends on the eye's curve.
    apex = cy + SCALE * (330 - 634 * lid)
    ends = apex + SCALE * 300 * lid
    bend = 2 * apex - ends  # the control point that puts the curve's highest point at apex
    left, right = cx - 352 * SCALE, cx + 352 * SCALE
    return f"""
      <g clip-path="url(#lid)">
        <path d="M {left:.1f},{cy + r + 40:.1f} H {right:.1f} V {ends:.1f} Q {cx},{bend:.1f} {left:.1f},{ends:.1f} Z" fill="{SKIN}"/>
        <path d="M {left:.1f},{ends:.1f} Q {cx},{bend:.1f} {right:.1f},{ends:.1f}" fill="none"
              stroke="{LASH}" stroke-width="{18 * SCALE:.1f}" stroke-linecap="round"/>
      </g>"""


def brow(twitch):
    """The brow tilted by twitch degrees: skin over where it was, then the
    picture again, cut to the brow's outline and turned."""
    if abs(twitch) < 0.005:  # too small a tilt to show: leave the picture as it is
        return ""
    return f"""
      <polygon points="{BROW}" fill="{SKIN}"/>
      <g transform="rotate({twitch:.2f} {BROW_PIVOT[0]} {BROW_PIVOT[1]})" clip-path="url(#brow)">
        <image href="{ICON.name}" width="1024" height="1024"/>
      </g>"""


def squircle(cx, cy, size, n=5, steps=360):
    """A superellipse, close to the shape macOS gives app icons."""
    points = []
    for i in range(steps):
        t = 2 * math.pi * i / steps
        c, s = math.cos(t), math.sin(t)
        x = math.copysign(abs(c) ** (2 / n), c)
        y = math.copysign(abs(s) ** (2 / n), s)
        points.append(f"{cx + x * size / 2:.2f},{cy + y * size / 2:.2f}")
    return "M " + " L ".join(points) + " Z"


def frame_svg(look=0.0, lid=0.0, twitch=0.0):
    """One frame, laid out like docs/app-icon.png: the picture at 824/1024 of
    the canvas, nudged up 4 px, inside the rounded shape. The still has a soft
    shadow too, which a GIF can't hold: its transparency is all or nothing."""
    inner = SIZE * 824 / 1024
    left, top = (SIZE - inner) / 2, (SIZE - inner) / 2 - 4
    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {SIZE} {SIZE}" width="{SIZE}" height="{SIZE}">
  <defs>
    <!-- A mask, not a clip: the frame is put together first and cut out once,
         so nothing underneath shows through along the cut. -->
    <mask id="shape"><path d="{squircle(SIZE / 2, SIZE / 2 - 4, inner)}" fill="#fff"/></mask>
    <!-- A hair inside the eye's edge, so the picture's own edge is kept. -->
    <clipPath id="eye"><circle cx="{EYE[0]}" cy="{EYE[1]}" r="{EYE[2] - 1.2:.2f}"/></clipPath>
    <!-- A hair outside it, so the shut lid covers that edge. -->
    <clipPath id="lid"><circle cx="{EYE[0]}" cy="{EYE[1]}" r="{EYE[2] + 2:.2f}"/></clipPath>
    <clipPath id="brow"><polygon points="{BROW}"/></clipPath>
  </defs>
  <g mask="url(#shape)">
    <g transform="translate({left:g} {top:g}) scale({inner / 1024:g})">
      <image href="{ICON.name}" width="1024" height="1024"/>{eye(look)}{eyelid(lid)}{brow(twitch)}
    </g>
  </g>
</svg>
"""


def ease(a, b, t):
    """0 before a, 1 after b, smooth in between."""
    u = min(max((t - a) / (b - a), 0), 1)
    return u * u * (3 - 2 * u)


def pose(t):
    """Where everything is t seconds into the loop: a look left, a look right, a blink, then a brow twitch."""
    look = -ease(1.0, 1.35, t) + 2 * ease(1.9, 2.4, t) - ease(3.0, 3.35, t)
    lid = ease(4.0, 4.1, t) - ease(4.16, 4.32, t)
    u = min(max((t - 4.9) / 0.6, 0), 1)
    twitch = 4 * math.sin(4 * math.pi * u) * (1 - u)
    return look, lid, twitch


def render(svg, png):
    subprocess.run(["rsvg-convert", "-w", str(SIZE), "-h", str(SIZE), "-o", str(png), str(svg)], check=True)


def main():
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        # rsvg-convert only loads a picture that sits beside the SVG asking for it.
        shutil.copyfile(ICON, tmp / ICON.name)
        drawn = {}  # each pose's SVG, and the PNG it came out as
        shots = []  # each picture in turn, and how many frames it stays up
        for f in range(SECONDS * FPS):
            svg = frame_svg(*pose(f / FPS))
            if svg not in drawn:
                (tmp / "frame.svg").write_text(svg)
                render(tmp / "frame.svg", tmp / "frame.png")
                drawn[svg] = (tmp / "frame.png").read_bytes()
            if shots and shots[-1][0] == drawn[svg]:
                shots[-1][1] += 1
            else:
                shots.append([drawn[svg], 1])
        # ffmpeg writes every frame of a see-through GIF in full, and for most
        # of the loop the cyclops is at rest. So a run of frames that look the
        # same goes in once, and stays up for as long as the run lasted.
        listing = ["ffconcat version 1.0"]
        for i, (png, frames) in enumerate(shots):
            (tmp / f"{i:03d}.png").write_bytes(png)
            # Timed in frames, so each picture's time lands on a frame exactly.
            listing += [f"file '{i:03d}.png'", f"option framerate {FPS}", f"duration {frames / FPS}"]
        (tmp / "shots.txt").write_text("\n".join(listing) + "\n")
        # One palette for the whole loop. Pixels are either shown or not, so
        # the corners outside the rounded shape are fully transparent.
        subprocess.run(
            [
                # -safe 0: the list sets an option, which ffmpeg only takes from a list it's told to trust.
                "ffmpeg", "-y", "-loglevel", "error", "-f", "concat", "-safe", "0", "-i", str(tmp / "shots.txt"),
                "-filter_complex",
                "[0:v]split[a][b];[a]palettegen=reserve_transparent=1:stats_mode=full[p];"
                "[b][p]paletteuse=dither=none:alpha_threshold=128",
                "-fps_mode", "passthrough",
                # The last frame has no next one to time it by: say how long it stays up, in hundredths.
                "-final_delay", str(round(shots[-1][1] * 100 / FPS)),
                "-loop", "0", str(GIF_OUT),
            ],
            check=True,
        )
    print(f"Wrote {GIF_OUT.relative_to(ROOT)}: {len(shots)} pictures for {SECONDS * FPS} frames")


if __name__ == "__main__":
    main()
