"""Write the Y plane of a yuv420p raw file (8-bit, frames back to back) as a raw luma file.

usage: extract_y.py YUV420P_RAW WIDTH HEIGHT OUT_RAW

Make the input with: ffmpeg -i STREAM.mkv -f rawvideo -pix_fmt yuv420p STREAM.yuv
Do not use a gray conversion: it rescales the levels (16..235 to 0..255) and changes the rounding of the interpolation.
"""
import sys

import numpy as np

src, w, h, out = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
frame = w * h * 3 // 2
data = np.fromfile(src, dtype=np.uint8)
assert data.size % frame == 0, ("not a whole number of yuv420p frames", data.size, frame)
n = data.size // frame
np.ascontiguousarray(data.reshape(n, frame)[:, : w * h]).tofile(out)
print("wrote %d frames of luma to %s" % (n, out))
