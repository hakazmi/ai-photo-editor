"""Parametric recipe model + Levenberg-Marquardt fitter for tools/fit_filters.py (tooling only).

A recipe is a flat parameter vector (all named, all visible in the output JSON):
temperature, tint, exposure, contrast, fade, rolloff, saturation, vibrance, split toning (as two tint
vectors), per-channel tone curves (6 control points each), optional selective hue bands (shift, sat, lum) and B&W mix.
"""
from __future__ import annotations

import math

import warnings

import numpy as np

warnings.filterwarnings("ignore", message=".*encountered in matmul")   # spurious numpy/Accelerate FP flags

from grade import grade, srgb_to_lab

CURVE_X = [0.0, 0.2, 0.4, 0.6, 0.8, 1.0]
SCALARS = ["temperature", "tint", "exposure", "contrast", "fade", "rolloff", "saturation", "vibrance",
           "shadowA", "shadowB", "highlightA", "highlightB"]
# Regularisation strength per scalar (pulls towards "no change" so redundant params stay small).
REG = {"temperature": 0.6, "tint": 0.6, "exposure": 0.4, "contrast": 0.4, "fade": 1.0, "rolloff": 0.5,
       "saturation": 0.3, "vibrance": 0.6, "shadowA": 1.5, "shadowB": 1.5, "highlightA": 1.5, "highlightB": 1.5}


class Model:
    def __init__(self, bands=(), bw=False):
        self.bands = [dict(b) for b in bands]      # each: hue, width (fixed); shift, sat (fitted)
        self.bw = bw
        self.names = list(SCALARS) + [f"{ch}{i}" for ch in "rgb" for i in range(len(CURVE_X))]
        self.names += [f"band{i}_{k}" for i in range(len(self.bands)) for k in ("shift", "sat", "lum")]
        if bw:
            self.names += ["bwR", "bwG", "bwB"]

    def zeros(self):
        return np.zeros(len(self.names))

    def recipe(self, p):
        v = dict(zip(self.names, p))
        g = {
            "temperature": v["temperature"], "tint": v["tint"], "exposure": v["exposure"],
            "contrast": float(np.clip(v["contrast"], -0.5, 1.0)),
            "fade": float(np.clip(v["fade"], 0, 0.25)),
            "rolloff": float(np.clip(v["rolloff"], 0, 0.5)),
            "saturation": float(max(0.0, 1 + v["saturation"])),
            "vibrance": float(np.clip(v["vibrance"], -0.5, 1.0)),
        }
        sh, ss = tint_to_hue(v["shadowA"], v["shadowB"])
        hh, hs = tint_to_hue(v["highlightA"], v["highlightB"])
        g["split"] = {"shadowHue": sh, "shadowSat": ss, "highlightHue": hh, "highlightSat": hs}
        curves = {}
        for ch in "rgb":
            ys = [x + v[f"{ch}{i}"] for i, x in enumerate(CURVE_X)]
            ys = np.maximum.accumulate(np.clip(ys, 0, 1))
            curves[ch] = [[x, float(y)] for x, y in zip(CURVE_X, ys)]
        g["curves"] = curves
        if self.bands:
            g["hueShifts"] = [{"hue": b["hue"], "width": b["width"],
                               "shift": float(np.clip(v[f"band{i}_shift"], -60, 60)),
                               "sat": float(np.clip(v[f"band{i}_sat"], -0.9, 1.5)),
                               "lum": float(np.clip(v[f"band{i}_lum"], -0.3, 0.3))}
                              for i, b in enumerate(self.bands)]
        if self.bw:
            g["bw"] = [float(max(0.02, 1 + v[k])) for k in ("bwR", "bwG", "bwB")]
            g["saturation"] = 1.0
        return g

    def regularisation(self, p):
        v = dict(zip(self.names, p))
        out = [REG[k] * 0.05 * v[k] for k in SCALARS]
        for ch in "rgb":
            ys = np.array([v[f"{ch}{i}"] for i in range(len(CURVE_X))])
            out += list(0.10 * ys) + list(0.6 * np.diff(ys, 2))     # small and smooth
        out += [0.002 * v[n] for n in self.names if n.endswith("_shift")]
        out += [0.2 * v[n] for n in self.names if n.endswith("_lum")]
        return np.array(out)


def tint_to_hue(a, b):
    """Split-toning vector (a, b) -> (hue degrees, saturation)."""
    return float(math.degrees(math.atan2(b, a)) % 360), float(math.hypot(a, b))


def residuals(model, p, src, target_lab, sqrt_w, vfac):
    out = grade(src, model.recipe(p)) * vfac[:, None]
    diff = (srgb_to_lab(out) - target_lab) * sqrt_w[:, None]
    return np.concatenate([diff.ravel() / math.sqrt(len(src)), model.regularisation(p)])


def fit(model, p0, src, target, weights, vfac=1.0, iters=30):
    """Levenberg-Marquardt with forward-difference Jacobian."""
    target_lab = srgb_to_lab(target)
    sqrt_w = np.sqrt(weights / weights.mean())
    vfac = np.broadcast_to(np.asarray(vfac, dtype=float), (len(src),))
    f = lambda q: residuals(model, q, src, target_lab, sqrt_w, vfac)
    p, r = p0.copy(), f(p0)
    cost, lam, eps = r @ r, 1e-2, 1e-3
    for _ in range(iters):
        jac = np.empty((r.size, p.size))
        for j in range(p.size):
            q = p.copy()
            q[j] += eps
            jac[:, j] = (f(q) - r) / eps
        jtj, jtr = jac.T @ jac, jac.T @ r
        improved = False
        for _ in range(6):
            step = np.linalg.solve(jtj + lam * (np.diag(np.diag(jtj)) + 1e-9 * np.eye(p.size)), -jtr)
            q = p + step
            rq = f(q)
            if rq @ rq < cost:
                p, r, cost, lam, improved = q, rq, rq @ rq, lam * 0.4, True
                break
            lam *= 4
        if not improved or np.abs(step).max() < 1e-5:
            break
    return p, cost


def delta_e(a, b):
    """Mean CIE76 ΔE between two sRGB arrays."""
    return float(np.linalg.norm(srgb_to_lab(a) - srgb_to_lab(b), axis=-1).mean())
