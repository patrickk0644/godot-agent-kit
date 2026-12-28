#!/usr/bin/env python3
"""zfight_scan.py: find z-fighting in a triangle dump written by addons/agent_kit/dump_scene.gd.

Z-fighting is two surfaces lying in (almost) the same plane: the depth buffer cannot decide which one is in front and
the pixels flicker as the camera moves. A screenshot rarely shows it and no source file contains it when the geometry
is placed from code, so this script looks for it in the triangles of the running scene.

    python zfight_scan.py <dump folder> [--out=<folder>] [--fail-on=tight|near|wide|none]

A pair is reported when the centroid of one triangle lies on the plane of another triangle (within --wide, 15 mm),
inside its outline, and the two face the same way (|dot| > 0.999). Pairs are then graded:

    tight          gap <= 0.6 mm   flickers in game; fix these first
    near           gap <= 3 mm     flickers from a few metres away
    wide           gap <= 15 mm    usually fine up close, can shimmer at a distance
    back_to_back   opposite-facing, gap < 1 mm, and one side uses a double-sided material (both get drawn)

Only VISIBLE pairs are graded: the two triangles differ in material or in vertex colour (two coplanar faces with the
same material look identical whichever wins). Transparent surfaces are ignored (draw order decides, not depth).
A pair is dropped as hidden when
    covered    another opaque surface facing the same way lies 15 mm .. 15 cm in front of it (a cladding panel), or
    embedded   the first face hit along its normal is seen from behind (the pair is inside a closed solid), or
    squeezed   an opposite-facing face lies within 8 cm in front of it (the base of a prop resting on the floor).
The embedded / squeezed tests only handle axis-aligned normals. --no-occlusion turns all three off.

Output: <out>/zfight_report.txt (readable) and <out>/zfight_report.json (same data for scripts).
Exit code: 1 if any pair of the --fail-on grade (default: tight) or worse was found, else 0.

Needs numpy and scipy.
"""
import argparse
import collections
import itertools
import json
import os
import re
import sys
import time

import numpy as np

TILE = 32.0        # the scene is scanned in tiles of this size (m) to bound memory
BIG_R = 30.0       # triangles with a larger bounding radius are tested one by one instead of through the KD tree
MIN_AREA = 4e-6    # m2; smaller triangles are ignored as queries
SQUEEZED = 0.08    # m; see "squeezed" above
T0 = time.time()


def log(msg):
    print("  %s (%.0f s)" % (msg, time.time() - T0), flush=True)


def family(path):
    """Source family of a node path: last two parts with numbers and auto-generated name suffixes removed, so that
    Crate12 and Crate47 are counted together."""
    p = path.split("/")
    name = re.sub(r"@?[A-Za-z]*Instance3D@\d+@?", "~", p[-1])
    name = re.sub(r"[-_]?-?\d+", "", name)
    parent = re.sub(r"[-_]?-?\d+", "", re.sub(r"@?[A-Za-z0-9]*@\d+@?", "~", p[-2])) if len(p) > 1 else ""
    return (parent + "/" + name)[:48]


def load(folder, skip):
    """Returns world-space triangles P (n, 3, 3) float32 with OUTWARD normals, material index M, first-vertex colour C,
    surface index S, transparent flag T, material names, surface records."""
    with open(os.path.join(folder, "surfaces.json"), encoding="utf-8") as f:
        meta = json.load(f)
    raw = np.fromfile(os.path.join(folder, "triangles.bin"), dtype=np.uint8)
    P, M, C, S, T = [], [], [], [], []
    mat_names, mat_no = [], {}
    surfaces = meta["surfaces"]
    for si, rec in enumerate(surfaces):
        low = rec["path"].lower()
        if any(t in low for t in skip):
            continue
        o, nv, ni, nc = rec["offset"], rec["nv"], rec["ni"], rec["nc"]
        v = raw[o:o + nv * 12].view(np.float32).reshape(nv, 3).astype(np.float64)
        o += nv * 12
        if ni:
            ix = raw[o:o + ni * 4].view(np.int32).reshape(-1, 3)
            o += ni * 4
        else:
            ix = np.arange(nv - nv % 3, dtype=np.int32).reshape(-1, 3)
        if nc:
            c = raw[o:o + nc * 16].view(np.float32).reshape(nc, 4)[:, :3]
        else:
            c = np.ones((nv, 3), dtype=np.float32)
        name = rec["material"]
        if name not in mat_no:
            mat_no[name] = len(mat_names)
            mat_names.append(name)
        tri = v[ix]                                   # (n, 3, 3) local space
        first_colour = c[ix[:, 0]]
        for x in rec["xforms"]:
            x = np.array(x, dtype=np.float64)
            B = x[:9].reshape(3, 3)                    # rows are the basis vectors
            w = (tri @ B + x[9:12]).astype(np.float32)
            # Godot front faces are wound CLOCKWISE, so cross(e1, e2) points inward. Flip the winding to get outward
            # normals. A mirrored instance (negative determinant) is already flipped by the engine: leave it.
            if np.linalg.det(B) > 0.0:
                w = w[:, ::-1, :]
            n = len(ix)
            P.append(w)
            M.append(np.full(n, mat_no[name], dtype=np.int32))
            C.append(first_colour)
            S.append(np.full(n, si, dtype=np.int32))
            T.append(np.full(n, bool(rec.get("transparent")), dtype=bool))
    if not P:
        z = np.zeros(0, dtype=np.int32)
        return np.zeros((0, 3, 3), dtype=np.float32), z, np.zeros((0, 3), dtype=np.float32), z, np.zeros(0, dtype=bool), mat_names, surfaces, meta
    return (np.concatenate(P), np.concatenate(M), np.concatenate(C).astype(np.float32), np.concatenate(S),
            np.concatenate(T), mat_names, surfaces, meta)


def _barycentric(w, a, b):
    d00 = np.einsum("ij,ij->i", a, a)
    d01 = np.einsum("ij,ij->i", a, b)
    d11 = np.einsum("ij,ij->i", b, b)
    d20 = np.einsum("ij,ij->i", w, a)
    d21 = np.einsum("ij,ij->i", w, b)
    den = d00 * d11 - d01 * d01
    den = np.where(np.abs(den) < 1e-18, 1e-18, den)
    return (d11 * d20 - d01 * d21) / den, (d00 * d21 - d01 * d20) / den


def find_pairs(P, eps, workers):
    """Coplanar candidates among triangles P (float64). Returns query index, target index, gap, same-direction flag:
    the centroid of `query` lies within eps of the plane of `target`, inside its outline, normals parallel."""
    from scipy.spatial import cKDTree
    e1 = P[:, 1] - P[:, 0]
    e2 = P[:, 2] - P[:, 0]
    nr = np.cross(e1, e2)
    ln = np.linalg.norm(nr, axis=1)
    area = ln * 0.5
    nr = nr / np.maximum(ln, 1e-12)[:, None]
    cen = P.mean(axis=1)
    rad = np.sqrt(((P - cen[:, None, :]) ** 2).sum(axis=2).max(axis=1)) + eps
    found = []

    def test(qi, tj):
        m = qi != tj
        qi, tj = qi[m], tj[m]
        dot = np.einsum("ij,ij->i", nr[qi], nr[tj])
        m = np.abs(dot) > 0.999
        qi, tj, dot = qi[m], tj[m], dot[m]
        w = cen[qi] - P[tj, 0]
        dist = np.einsum("ij,ij->i", w, nr[tj])
        m = np.abs(dist) < eps
        qi, tj, dot, dist, w = qi[m], tj[m], dot[m], dist[m], w[m]
        u, v = _barycentric(w, e1[tj], e2[tj])
        m = (u > 1e-4) & (v > 1e-4) & (u + v < 1.0 - 1e-4)
        if m.any():
            found.append((qi[m], tj[m], np.abs(dist[m]), dot[m] > 0))

    empty = (np.zeros(0, dtype=np.int64), np.zeros(0, dtype=np.int64), np.zeros(0), np.zeros(0, dtype=bool))
    query = np.nonzero(area > MIN_AREA)[0]
    if not len(query):
        return empty
    tree = cKDTree(cen[query])
    order = query[np.argsort(rad[query], kind="stable")]
    small = order[rad[order] <= BIG_R]
    big = order[rad[order] > BIG_R]
    start = 0
    while start < len(small):
        r0 = rad[small[start]]
        step = 15_000 if r0 < 0.5 else (2000 if r0 < 2.0 else (300 if r0 < 6.0 else 60))   # keep the candidate arrays small
        tj0 = small[start:start + step]
        start += step
        res = tree.query_ball_point(cen[tj0], rad[tj0], workers=workers)
        counts = np.fromiter(map(len, res), dtype=np.int64, count=len(res))
        total = int(counts.sum())
        if not total:
            continue
        flat = np.fromiter(itertools.chain.from_iterable(res), dtype=np.int64, count=total)
        test(query[flat], np.repeat(tj0, counts))
    cq = cen[query]
    for j in big.tolist():
        m = np.abs((cq - P[j, 0]) @ nr[j]) < eps
        if m.any():
            qi = query[m]
            test(qi, np.full(len(qi), j, dtype=np.int64))
    if not found:
        return empty
    return (np.concatenate([a[0] for a in found]), np.concatenate([a[1] for a in found]),
            np.concatenate([a[2] for a in found]), np.concatenate([a[3] for a in found]))


def covered(P, nr, pts, pn, dmin, dmax, workers):
    """Which points are covered by another triangle facing the same way (dot > 0.5) that lies dmin..dmax in front of
    them along their own normal? P float64 triangles with normals nr; pts / pn the points and their normals."""
    from scipy.spatial import cKDTree
    out = np.zeros(len(pts), dtype=bool)
    if not len(pts) or not len(P):
        return out
    e1 = P[:, 1] - P[:, 0]
    e2 = P[:, 2] - P[:, 0]
    cen = P.mean(axis=1)
    rad = np.sqrt(((P - cen[:, None, :]) ** 2).sum(axis=2).max(axis=1)) + dmax
    tree = cKDTree(pts)

    def test(pi, tj):
        if not len(pi):
            return
        w = pts[pi] - P[tj, 0]
        dist = np.einsum("ij,ij->i", w, nr[tj])                 # the point must be BEHIND the covering plane
        m = (dist < -dmin) & (dist >= -dmax) & (np.einsum("ij,ij->i", pn[pi], nr[tj]) > 0.5)
        pi, tj, w = pi[m], tj[m], w[m]
        if not len(pi):
            return
        u, v = _barycentric(w, e1[tj], e2[tj])
        m = (u > -1e-3) & (v > -1e-3) & (u + v < 1.0 + 1e-3)
        out[pi[m]] = True

    order = np.argsort(rad, kind="stable")
    small = order[rad[order] <= BIG_R]
    big = order[rad[order] > BIG_R]
    start = 0
    while start < len(small):
        r0 = rad[small[start]]
        step = 200_000 if r0 < 0.5 else (20_000 if r0 < 2.0 else (2000 if r0 < 6.0 else 200))
        tj0 = small[start:start + step]
        start += step
        res = tree.query_ball_point(cen[tj0], rad[tj0], workers=workers)
        counts = np.fromiter(map(len, res), dtype=np.int64, count=len(res))
        total = int(counts.sum())
        if not total:
            continue
        flat = np.fromiter(itertools.chain.from_iterable(res), dtype=np.int64, count=total)
        test(flat, np.repeat(tj0, counts))
    for j in big.tolist():
        d = (pts - P[j, 0]) @ nr[j]
        pi = np.nonzero((d < -dmin) & (d >= -dmax))[0]
        test(pi, np.full(len(pi), j, dtype=np.int64))
    return out


def embedded(P, nr, area, pts, pn, dmin, dmax, h=0.5):
    """Embedded / squeezed test for points with axis-aligned normals. A ray leaves each point along its normal:
    if the FIRST face it hits within dmin..dmax faces the same way, the ray hit that face from behind, so the point is
    inside a closed solid (floor under a wall, a box pushed into another box) and cannot be seen. If the first hit
    faces the other way (a ceiling, the underside of a table) the point is in the open.
    Squeezed: an opposite-facing face within SQUEEZED in front of the point.
    Triangles are binned on a grid of cell size h in the plane perpendicular to the axis; large ones are tested singly."""
    out = np.zeros(len(pts), dtype=bool)
    if not len(pts):
        return out
    OFS = 100000
    for a in range(3):
        u, v = ((1, 2), (0, 2), (0, 1))[a]
        if not (np.abs(pn[:, a]) > 0.999).any():
            continue
        tsel = np.nonzero((np.abs(nr[:, a]) > 0.2) & (area > MIN_AREA))[0]
        if not len(tsel):
            continue
        tu = P[tsel][:, :, u].astype(np.float64)
        tv = P[tsel][:, :, v].astype(np.float64)
        ta = P[tsel][:, :, a].astype(np.float64)
        na = nr[tsel, a]
        u0, u1, v0, v1 = tu.min(axis=1), tu.max(axis=1), tv.min(axis=1), tv.max(axis=1)
        iu0 = np.floor(u0 / h).astype(np.int64) + OFS
        iv0 = np.floor(v0 / h).astype(np.int64) + OFS
        cu = np.floor(u1 / h).astype(np.int64) + OFS - iu0 + 1
        cv = np.floor(v1 / h).astype(np.int64) + OFS - iv0 + 1
        small = (cu <= 4) & (cv <= 4)
        keys, tris = [], []
        for du in range(4):
            for dv in range(4):
                m = np.nonzero(small & (du < cu) & (dv < cv))[0]
                if len(m):
                    keys.append((iu0[m] + du) * (2 * OFS) + iv0[m] + dv)
                    tris.append(m)
        keys = np.concatenate(keys) if keys else np.zeros(0, dtype=np.int64)
        tris = np.concatenate(tris) if tris else np.zeros(0, dtype=np.int64)
        order = np.argsort(keys, kind="stable")
        keys, tris = keys[order], tris[order]
        big = np.nonzero(~small)[0]
        for sgn in (1.0, -1.0):
            psel = np.nonzero(pn[:, a] * sgn > 0.999)[0]
            if not len(psel):
                continue
            pu, pv, pa = pts[psel, u], pts[psel, v], pts[psel, a]
            d_same = np.full(len(psel), np.inf)      # nearest face ahead that faces the same way
            d_opp = np.full(len(psel), np.inf)       # nearest face ahead that faces the other way
            d_touch = np.full(len(psel), np.inf)     # nearest opposite-facing face, starting 1 mm behind (squeezed test)

            def test(pi, ti):
                if not len(pi):
                    return
                x0, y0 = tu[ti, 0], tv[ti, 0]
                e1x, e1y = tu[ti, 1] - x0, tv[ti, 1] - y0
                e2x, e2y = tu[ti, 2] - x0, tv[ti, 2] - y0
                den = e1x * e2y - e2x * e1y
                den = np.where(np.abs(den) < 1e-12, 1e-12, den)
                wx, wy = pu[pi] - x0, pv[pi] - y0
                b1 = (wx * e2y - e2x * wy) / den
                b2 = (e1x * wy - wx * e1y) / den
                m = (b1 >= -1e-4) & (b2 >= -1e-4) & (b1 + b2 <= 1.0 + 1e-4)
                pi, ti, b1, b2 = pi[m], ti[m], b1[m], b2[m]
                d = (ta[ti, 0] + b1 * (ta[ti, 1] - ta[ti, 0]) + b2 * (ta[ti, 2] - ta[ti, 0]) - pa[pi]) * sgn
                m = (d > -0.001) & (d <= dmax)
                pi, ti, d = pi[m], ti[m], d[m]
                same = na[ti] * sgn > 0
                np.minimum.at(d_touch, pi[~same], d[~same])
                m = d > dmin
                pi, d, same = pi[m], d[m], same[m]
                np.minimum.at(d_same, pi[same], d[same])
                np.minimum.at(d_opp, pi[~same], d[~same])

            pk = (np.floor(pu / h).astype(np.int64) + OFS) * (2 * OFS) + np.floor(pv / h).astype(np.int64) + OFS
            lo = np.searchsorted(keys, pk, side="left")
            counts = np.searchsorted(keys, pk, side="right") - lo
            start = 0
            while start < len(psel):
                end = start
                total = 0
                while end < len(psel) and (total == 0 or total + counts[end] <= 4_000_000):
                    total += int(counts[end])
                    end += 1
                if total:
                    cnt = counts[start:end]
                    pi = np.repeat(np.arange(start, end), cnt)
                    ic = np.arange(total) - np.repeat(np.cumsum(cnt) - cnt, cnt) + np.repeat(lo[start:end], cnt)
                    test(pi, tris[ic])
                start = end
            for j in big.tolist():
                pi = np.nonzero((pu >= u0[j]) & (pu <= u1[j]) & (pv >= v0[j]) & (pv <= v1[j]))[0]
                if len(pi):
                    test(pi, np.full(len(pi), j, dtype=np.int64))
            out[psel] |= (np.isfinite(d_same) & (d_same < d_opp)) | (d_touch <= SQUEEZED)
    return out


def first_per_query(Q, key):
    """Index of the row with the smallest key for every distinct query triangle (one count per triangle)."""
    s = np.lexsort((key, Q))
    q = Q[s]
    head = np.ones(len(q), dtype=bool)
    head[1:] = q[1:] != q[:-1]
    return s[head]


def main():
    ap = argparse.ArgumentParser(description="Find z-fighting in a dump made by addons/agent_kit/dump_scene.gd")
    ap.add_argument("dump", help="folder holding triangles.bin and surfaces.json")
    ap.add_argument("--out", default="", help="folder for the report (default: the dump folder)")
    ap.add_argument("--wide", type=float, default=0.015, help="widest gap that is reported at all, m (default 0.015)")
    ap.add_argument("--near", type=float, default=0.003, help="upper bound of the 'near' grade, m (default 0.003)")
    ap.add_argument("--tight", type=float, default=0.0006, help="upper bound of the 'tight' grade, m (default 0.0006)")
    ap.add_argument("--clusters", type=int, default=40, help="clusters listed per grade (default 40)")
    ap.add_argument("--workers", type=int, default=4, help="KD-tree worker threads (default 4)")
    ap.add_argument("--skip", default="", help="comma-separated substrings of node paths to ignore (case-insensitive)")
    ap.add_argument("--no-occlusion", action="store_true", help="do not drop covered / embedded / squeezed pairs")
    ap.add_argument("--fail-on", choices=["tight", "near", "wide", "none"], default="tight",
                    help="exit with code 1 when a pair of this grade or worse exists (default tight)")
    a = ap.parse_args()
    out_dir = a.out or a.dump
    os.makedirs(out_dir, exist_ok=True)
    skip = [s.strip().lower() for s in a.skip.split(",") if s.strip()]

    P, M, C, S, T, mat_names, surfaces, meta = load(a.dump, skip)
    n_all = len(P)
    keep = ~T
    P, M, C, S = P[keep], M[keep], C[keep], S[keep]
    print("loaded %d triangles (%d transparent ignored) from %d surfaces, scene %s" % (
        len(P), n_all - len(P), len(surfaces), meta.get("scene", "?")), flush=True)
    if meta.get("multimesh_instances_skipped"):
        print("  warning: the dump was made headless, %d MultiMesh instances are missing" % meta["multimesh_instances_skipped"])

    grades = ["tight", "near", "wide", "back_to_back"]
    result = {"scene": meta.get("scene"), "triangles": int(len(P)), "thresholds_mm": {
        "tight": a.tight * 1000, "near": a.near * 1000, "wide": a.wide * 1000}, "summary": {}, "clusters": {}}
    lines = []
    if len(P):
        cen = P.mean(axis=1)
        lo = P.min(axis=1)
        hi = P.max(axis=1)
        x0, z0 = float(cen[:, 0].min()), float(cen[:, 2].min())
        x1, z1 = float(cen[:, 0].max()), float(cen[:, 2].max())
        nx = max(1, int(np.ceil((x1 - x0) / TILE)))
        nz = max(1, int(np.ceil((z1 - z0) / TILE)))
        kx = np.clip(((cen[:, 0] - x0) // TILE).astype(np.int64), 0, nx - 1)
        kz = np.clip(((cen[:, 2] - z0) // TILE).astype(np.int64), 0, nz - 1)
        GQ, GT, GD, GS = [], [], [], []
        for ix in range(nx):
            for iz in range(nz):
                home = (kx == ix) & (kz == iz)
                if not home.any():
                    continue
                ax0, az0 = x0 + ix * TILE - a.wide, z0 + iz * TILE - a.wide
                ax1, az1 = ax0 + TILE + 2 * a.wide, az0 + TILE + 2 * a.wide
                cand = np.nonzero((hi[:, 0] >= ax0) & (lo[:, 0] <= ax1) & (hi[:, 2] >= az0) & (lo[:, 2] <= az1))[0]
                qi, tj, gap, same = find_pairs(P[cand].astype(np.float64), a.wide, a.workers)
                if len(qi):
                    gq = cand[qi]
                    m = home[gq]
                    GQ.append(gq[m]); GT.append(cand[tj][m]); GD.append(gap[m]); GS.append(same[m])
        if GQ:
            Q = np.concatenate(GQ); TG = np.concatenate(GT); GAP = np.concatenate(GD); SAME = np.concatenate(GS)
        else:
            Q = TG = np.zeros(0, dtype=np.int64); GAP = np.zeros(0); SAME = np.zeros(0, dtype=bool)
        log("%d candidate pairs in %d tile(s)" % (len(Q), nx * nz))

        P64 = P.astype(np.float64)
        nrm = np.cross(P64[:, 1] - P64[:, 0], P64[:, 2] - P64[:, 0])
        area = np.linalg.norm(nrm, axis=1) * 0.5
        nrm = nrm / np.maximum(2 * area, 1e-12)[:, None]
        visible = (M[Q] != M[TG]) | (np.abs(C[Q] - C[TG]).max(axis=1) > 0.02) if len(Q) else np.zeros(0, dtype=bool)
        double_sided = np.array([bool(r.get("double_sided")) for r in surfaces], dtype=bool)
        either_double = double_sided[S[Q]] | double_sided[S[TG]] if len(Q) else np.zeros(0, dtype=bool)

        n_hidden = 0
        if not a.no_occlusion and len(Q):
            want = SAME & visible
            uq = np.unique(Q[want])
            hidden = np.zeros(len(P), dtype=bool)
            if len(uq):
                ux = np.clip(((cen[uq][:, 0] - x0) // TILE).astype(np.int64), 0, nx - 1)
                uz = np.clip(((cen[uq][:, 2] - z0) // TILE).astype(np.int64), 0, nz - 1)
                for ix in range(nx):
                    for iz in range(nz):
                        sel = uq[(ux == ix) & (uz == iz)]
                        if not len(sel):
                            continue
                        ax0, az0 = x0 + ix * TILE - 0.2, z0 + iz * TILE - 0.2
                        cand = np.nonzero((hi[:, 0] >= ax0) & (lo[:, 0] <= ax0 + TILE + 0.4) & (hi[:, 2] >= az0)
                                          & (lo[:, 2] <= az0 + TILE + 0.4) & (area > MIN_AREA))[0]
                        hidden[sel] = covered(P64[cand], nrm[cand], cen[sel].astype(np.float64), nrm[sel], a.wide, 0.15, a.workers)
                hidden[uq] |= embedded(P, nrm, area, cen[uq].astype(np.float64), nrm[uq], a.wide, 12.0)
            n_hidden = int((hidden[Q] & want).sum())
            visible = visible & ~hidden[Q]
            log("%d visible candidate pairs dropped as covered / embedded / squeezed" % n_hidden)

        masks = {
            "tight": SAME & visible & (GAP <= a.tight),
            "near": SAME & visible & (GAP > a.tight) & (GAP <= a.near),
            "wide": SAME & visible & (GAP > a.near),
            "back_to_back": ~SAME & (GAP < 0.001) & either_double,
        }
        titles = {
            "tight": "TIGHT (gap <= %.2f mm): flickers in game, fix first" % (a.tight * 1000),
            "near": "NEAR (%.2f .. %.1f mm): flickers from a few metres away" % (a.tight * 1000, a.near * 1000),
            "wide": "WIDE (%.1f .. %.1f mm): fine up close, may shimmer far away" % (a.near * 1000, a.wide * 1000),
            "back_to_back": "BACK TO BACK (opposite faces < 1 mm apart, one side double-sided)",
        }
        result["summary"]["same_material_pairs_ignored"] = int((SAME & ~((M[Q] != M[TG]) | (np.abs(C[Q] - C[TG]).max(axis=1) > 0.02))).sum()) if len(Q) else 0
        result["summary"]["hidden_pairs_dropped"] = n_hidden
        for g in grades:
            idx = np.nonzero(masks[g])[0]
            one = idx[first_per_query(Q[idx], GAP[idx])] if len(idx) else idx
            tri_area = float(area[Q[one]].sum()) if len(one) else 0.0
            result["summary"][g] = {"triangles": int(len(one)), "area_m2": round(tri_area, 4)}
            clusters = []
            lines.append("")
            lines.append("== %s: %d triangles, %.3f m2 ==" % (titles[g], len(one), tri_area))
            if len(one):
                c = cen[Q[one]]
                cell = np.round(c / 1.0).astype(np.int64)                 # 1 m clusters
                uqc, inv = np.unique(cell, axis=0, return_inverse=True)
                inv = inv.reshape(-1)
                carea = np.bincount(inv, weights=area[Q[one]], minlength=len(uqc))
                for u in np.argsort(-carea)[:a.clusters].tolist():
                    sel = np.nonzero(inv == u)[0]
                    p = c[sel].mean(axis=0)
                    i0 = sel[np.argmax(area[Q[one][sel]])]
                    qa, qb = int(Q[one][i0]), int(TG[one][i0])
                    rec = {
                        "position": [round(float(p[0]), 3), round(float(p[1]), 3), round(float(p[2]), 3)],
                        "triangles": int(len(sel)), "area_cm2": round(float(carea[u]) * 1e4, 1),
                        "gap_mm": round(float(GAP[one][sel].mean()) * 1000, 3),
                        "normal": [round(float(nrm[qa][0]), 2), round(float(nrm[qa][1]), 2), round(float(nrm[qa][2]), 2)],
                        "materials": [mat_names[M[qa]], mat_names[M[qb]]],
                        "nodes": [surfaces[S[qa]]["path"], surfaces[S[qb]]["path"]],
                    }
                    clusters.append(rec)
                    lines.append("  (%.2f, %.2f, %.2f) | %d tris, %.1f cm2 | gap %.2f mm | normal (%.2f, %.2f, %.2f) | %s <> %s | %s <> %s" % (
                        p[0], p[1], p[2], rec["triangles"], rec["area_cm2"], rec["gap_mm"], rec["normal"][0], rec["normal"][1],
                        rec["normal"][2], rec["materials"][0], rec["materials"][1], rec["nodes"][0], rec["nodes"][1]))
                fam = collections.Counter()
                for qa, qb in zip(Q[one].tolist(), TG[one].tolist()):
                    fam[tuple(sorted((family(surfaces[S[qa]]["path"]), family(surfaces[S[qb]]["path"]))))] += float(area[qa])
                lines.append("  by source family (m2): " + "; ".join("%s <> %s: %.3f" % (k[0], k[1], v) for k, v in fam.most_common(12)))
            result["clusters"][g] = clusters
    else:
        for g in grades:
            result["summary"][g] = {"triangles": 0, "area_m2": 0.0}
            result["clusters"][g] = []

    s = result["summary"]
    head = ["z-fight scan | scene %s | %d opaque triangles | %.0f s" % (meta.get("scene", "?"), len(P), time.time() - T0),
            "ZFIGHT tight=%d near=%d wide=%d back_to_back=%d (triangles; same-material pairs ignored: %d, hidden pairs dropped: %d)" % (
                s["tight"]["triangles"], s["near"]["triangles"], s["wide"]["triangles"], s["back_to_back"]["triangles"],
                s.get("same_material_pairs_ignored", 0), s.get("hidden_pairs_dropped", 0))]
    text = "\n".join(head + lines) + "\n"
    with open(os.path.join(out_dir, "zfight_report.txt"), "w", encoding="utf-8") as f:
        f.write(text)
    with open(os.path.join(out_dir, "zfight_report.json"), "w", encoding="utf-8") as f:
        json.dump(result, f, indent=1)
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except AttributeError:
        pass
    print(text, end="")
    print("report: %s" % os.path.join(out_dir, "zfight_report.txt"))
    order = {"tight": ["tight", "back_to_back"], "near": ["tight", "back_to_back", "near"],
             "wide": ["tight", "back_to_back", "near", "wide"], "none": []}[a.fail_on]
    return 1 if any(s[g]["triangles"] for g in order) else 0


if __name__ == "__main__":
    sys.exit(main())
