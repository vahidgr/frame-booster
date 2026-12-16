import numpy as np
def chambolle_tv(f, lam, iters=30, tau=0.125):
    px = np.zeros_like(f); py = np.zeros_like(f)
    for _ in range(iters):
        div = (px - np.roll(px, 1, 1)) + (py - np.roll(py, 1, 0))
        u = div - f / lam
        ux = np.roll(u, -1, 1) - u
        uy = np.roll(u, -1, 0) - u
        norm = np.sqrt(ux * ux + uy * uy)
        px = (px + tau * ux) / (1 + tau * norm)
        py = (py + tau * uy) / (1 + tau * norm)
    div = (px - np.roll(px, 1, 1)) + (py - np.roll(py, 1, 0))
    return f - lam * div
