"""Coefficient ROMs. All particle movement and image formation happen in the core."""

import math
from math import cos, pi, sin, sqrt
from pathlib import Path


def pack(*pairs):
    out = 0
    for n, width in pairs:
        assert -(1 << (width - 1)) <= n < 1 << width, (n, width)
        out = (out << width) | (n & ((1 << width) - 1))
    return out


def rom(name, bits, seq):
    with Path(f"{name}.hex").open("w", encoding="ascii") as f:
        for x in seq:
            assert 0 <= x < 1 << bits
            print(f"{x:0{(bits + 3) // 4}x}", file=f)


def kernel(k):
    r = sqrt((k + 0.5) / 256)
    q = (1 - r / 2) ** 2
    # Q8 radial acceleration per unit of displacement. Q8 viscous drag.
    return pack(
        (round(128 * q), 8),
        (round(48 * (1 - r * 0.5) / max(0.6, r)), 8),
        (round(40 * max(0, 0.80 - r) / max(0.35, r)), 9),
        (round(88 * max(0, 1.05 - r) / max(0.35, r)), 9),
        (round(9 * q), 5),
        (round(40 * max(0, 1.32 - r)), 6),
    )


# The cell rejection logic uses these exact zero tails.
assert all(kernel(i) >> 37 == 0 for i in range(900, 1024))
assert all(kernel(i) == 0 for i in range(983, 1024))
rom("kernel", 45, map(kernel, range(1024)))
# Collision shell 4.875 spacings around a 4.375 radius solid. Q9 outward correction.
rom(
    "shell",
    11,
    (
        round(512 * (4.875 / sqrt(max(1, (k + 0.5) / 64)) - 1)) if k < 1521 else 0
        for k in range(2048)
    ),
)
rom(
    "angle",
    24,
    (
        pack((round(1024 * cos(i * pi / 256)), 12), (round(1024 * sin(i * pi / 256)), 12))
        for i in range(512)
    ),
)


# 224 samples on a closed 3D loop. The last 32 addresses let the empty
# wave tank lower its first marble from above the highest possible particle.
def marble(i):
    k = i if i < 224 else i - 224 + 80
    a = 2 * pi * k / 224
    y = 1024 + 2432 * ((1 - cos(a)) / 2) ** 2
    if i >= 224:
        t = (i - 224) / 32
        y = 3456 + 2304 * (1 - t) ** 2 * (1 + 2 * t)
    return pack(
        (round(3584 + 2176 * sin(a)), 13), (round(y), 13), (round(2048 + 736 * sin(2 * a)), 13)
    )


rom("marble", 39, map(marble, range(256)))


def dome(index):
    sx, sy = (index >> 4) - 8, (index & 15) - 8
    r = 5
    height = r * r - sx * sx - sy * sy
    if height < 0:
        return 0
    z = sqrt(height)
    diffuse = (-sx * 0.47 - sy * 0.68 + z * 0.55) / r
    glint = max(0, (-sx * 0.34 - sy * 0.4 + z * 0.85) / r) ** 14
    return pack((round(z * 2) + 1, 6), (max(3, min(63, round(27 + 23 * diffuse + 16 * glint))), 6))


rom("dome", 12, map(dome, range(256)))


def rgb(r, g, b):
    def byte(x):
        return max(0, min(255, round(x)))

    return pack((byte(r), 8), (byte(g), 8), (byte(b), 8))


def light(x, y):
    # Unit reflection vector into a studio with three luminous soft boxes.
    d = math.exp
    key = d(-(((y + 0.78) / 0.11) ** 4) - ((x + 0.24) / 0.58) ** 6)
    rim = d(-(((x - 0.82) / 0.10) ** 4) - ((y + 0.27) / 0.57) ** 4)
    hot = d(-(((x + 0.66) / 0.045) ** 4) - ((y + 0.34) / 0.32) ** 4)
    thin = d(-(((y - 0.36) / 0.05) ** 2))
    return 275 * key + 200 * rim + 190 * hot + 50 * thin


def chrome(i):
    x, y = (i % 72 - 35) / 35, (i // 72 - 35) / 35
    if x * x + y * y > 1:
        return 0
    z = sqrt(max(0, 1 - x * x - y * y))
    rx, ry, rz = 2 * x * z, 2 * y * z, 2 * z * z - 1
    k = light(rx, ry) + 145 * (1 - z) ** 4
    base = 10 + 150 * max(0, -ry) ** 1.6 + 32 * max(0, rz)
    if ry > 0.12:
        check = int((rx + x * 0.4) / ry * 2 + 100) ^ int((rz + z * 0.4) / ry * 2 + 100)
        base = 15 + ((check & 1) * 32 + 20) * ry
    warm = 185 * math.exp(-(((ry - 0.15) / 0.045) ** 2))
    return ((round(70 * z) + 1) << 24) | rgb(
        base * 0.78 + k + warm, base * 0.93 + k + warm * 0.63, base * 1.16 + k + warm * 0.24 + 9
    )


# The slope stencil produces 12 units per unit screen-space gradient.
# I = (0,0,-1), outward N = normalize(-sx,-sy,12). Trace the two
# branches once per normal. Each pixel supplies its own origin and path.
def optics(i):
    sx, sy = ((i >> 6) + 32) % 64 - 32, (i + 32) % 64 - 32
    nz = 1 / sqrt(1 + (sx * sx + sy * sy) / 144)
    nx, ny = -sx * nz / 12, -sy * nz / 12
    rx, ry, rz = 2 * nx * nz, 2 * ny * nz, 2 * nz * nz - 1
    eta = 1 / 1.333
    a = eta * nz - sqrt(1 - eta * eta * (1 - nz * nz))
    path = 42 * a / (eta - a * nz)
    tx, ty = round(path * nx), round(path * ny)
    fresnel = 0.0204 + 0.9796 * (1 - nz) ** 5
    # HDR sky, dark horizon, broad window and a warmer strip lamp.
    e = math.exp
    sky = max(0, -ry * 0.87 + rz * 0.38)
    horizon = e(-(((ry + 0.18 * rz + 0.12) / 0.115) ** 2))
    key = e(-(((ry + 0.91) / 0.075) ** 2) - ((rx + 0.13) / 0.67) ** 6 - ((rz + 0.22) / 0.62) ** 4)
    strip = e(-(((rx - 0.80) / 0.064) ** 2) - ((ry + 0.38) / 0.56) ** 6 - ((rz - 0.16) / 0.50) ** 4)
    sun = e(-(((rx + 0.46) / 0.19) ** 2) - ((ry + 0.74) / 0.25) ** 2 - ((rz - 0.51) / 0.13) ** 2)
    gold = e(-(((ry + 0.42) / 0.065) ** 2) - ((rx + 0.46) / 0.65) ** 4 - ((rz + 0.83) / 0.25) ** 2)
    k = (91 * key + 109 * strip + 184 * sun) * (1 + 3 * fresnel)
    gl = 147 * gold
    w = sky**1.65 * (0.74 + 2 * fresnel)
    rim = 313 * fresnel
    r = k + gl + rim + 39 * w + 13 * horizon
    g = k + gl * 0.72 + rim + 102 * w + 40 * horizon + 4
    b = k + gl * 0.44 + rim + 114 * w + 56 * horizon + 11

    def ch(x):
        return max(0, min(63, round(x / 4)))

    return pack(
        (ch(r), 6), (ch(g), 6), (ch(b), 6), (tx, 6), (ty, 6), (min(3, int(fresnel * 12)), 2)
    ), pack((round(63 * rx), 7), (round(63 * ry), 7))


coeff = list(map(optics, range(4096)))
rom("water", 32, (c[0] for c in coeff))
rom("reflection_ray", 14, (c[1] for c in coeff))
rom(
    "inverse",
    12,
    (round(1024 / max(0.25, sin(i * pi / 256))) if i >= 24 else 0 for i in range(128)),
)


# Octahedral directions. Approximate the chrome hit origin offset by
# evaluating at 90 pixels along the reflected segment.
def mirror_address(i):
    x, y = (i % 72 - 35) / 35, (i // 72 - 35) / 35
    if x * x + y * y > 1:
        return 0
    z = sqrt(max(0, 1 - x * x - y * y))
    a, b, c = x * (35 + 180 * z), y * (35 + 180 * z), 35 * z + 90 * (2 * z * z - 1)
    s = 31 / (abs(a) + abs(b) + abs(c))
    u, v = a * s, b * s
    if c < 0:
        u, v = math.copysign(31 - abs(v), a), math.copysign(31 - abs(u), b)
    return (32 + round(v)) * 64 + 32 + round(u)


# Pack the 71 occupied scanlines of the marble
# into a single 12-bit address space for both hardware ROMs. The extent
# test is integer to retain boundary samples regardless of roundoff.
points = []
rows = []
for y in range(71):
    half = math.isqrt(35**2 - (y - 35) ** 2)
    rows.append(((len(points) + half) & 4095) << 6 | half)
    points.extend(y * 72 + x for x in range(35 - half, 36 + half))
assert len(points) <= 4096
rom("disc", 18, rows + [0] * (128 - len(rows)))
rom("silver", 31, [chrome(i) for i in points] + [0] * (4096 - len(points)))
rom("rays_disc", 12, [mirror_address(i) for i in points] + [0] * (4096 - len(points)))
rom("norm", 12, (round(31744 / max(k, 8)) for k in range(512)))
# Diagnostic type. Each glyph is seven rows of five bits.
glyphs = [
    [14, 17, 19, 21, 25, 17, 14],
    [4, 12, 4, 4, 4, 4, 14],
    [14, 17, 1, 2, 4, 8, 31],
    [30, 1, 1, 14, 1, 1, 30],
    [2, 6, 10, 18, 31, 2, 2],
    [31, 16, 16, 30, 1, 1, 30],
    [14, 16, 16, 30, 17, 17, 14],
    [31, 1, 2, 4, 8, 8, 8],
    [14, 17, 17, 14, 17, 17, 14],
    [14, 17, 17, 15, 1, 1, 14],
    [0] * 7,
    [14, 17, 17, 31, 17, 17, 17],
    [14, 17, 16, 16, 16, 17, 14],
    [31, 16, 16, 30, 16, 16, 31],
    [31, 16, 16, 30, 16, 16, 16],
    [17, 17, 17, 31, 17, 17, 17],
    [14, 4, 4, 4, 4, 4, 14],
    [16, 16, 16, 16, 16, 16, 31],
    [17, 27, 21, 21, 17, 17, 17],
    [17, 25, 25, 21, 19, 19, 17],
    [14, 17, 17, 17, 17, 17, 14],
    [30, 17, 17, 30, 16, 16, 16],
    [14, 17, 17, 17, 21, 18, 13],
    [30, 17, 17, 30, 20, 18, 17],
    [15, 16, 16, 14, 1, 1, 30],
    [31, 4, 4, 4, 4, 4, 4],
    [17, 17, 17, 17, 17, 17, 14],
    [30, 17, 17, 30, 17, 17, 30],
    [30, 17, 17, 17, 17, 17, 30],
    [17, 17, 10, 4, 10, 17, 17],
    [17, 17, 10, 4, 4, 4, 4],
    [14, 17, 16, 23, 17, 17, 14],
    [17, 17, 17, 17, 17, 10, 4],
    [17, 17, 17, 21, 21, 21, 10],
]
# Store the bitmap directly as a single-bit ROM. Quartus 18 otherwise
# flattens the variable bit select without reshaping the MIF data.
rom(
    "monitor",
    1,
    (
        (row >> (5 - x)) & 1 if 1 <= x <= 5 else 0
        for glyph in glyphs + [[0] * 7] * (64 - len(glyphs))
        for row in glyph + [0]
        for x in range(8)
    ),
)
