# Review: decoder step 2, round 11 — ALIGNED

Reviewer: Haiku review agent, read-only, against ROADMAPS.md section 2 and third_party/ffmpeg/README.md. Patches
0001 to 0009 (the reference), the probe, and the saved frame-thread check.

Findings (all PASS):
1. Nine patches apply in order to a clean FFmpeg 9.0.2 extraction; each touches tracked source only.
2. Lazy TU allocation (0009): allocated in hevc_frame_start only with the export; reallocated on size change; freed in
   the free path; the marker checks for NULL; the ENOMEM return precedes the new frame, so nothing leaks.
3. Export-off gating of the marker, the reset and the output deferral is correct, and the README states it accurately.
4. The frame-thread refusal is the first statement in hevc_decode_init.
5. The probe counts each error once, does not flush after an abort, and exits 0 only with a payload on every frame.
6. frame_threads_check.txt matches the modes and counts of frame_threads_check.c.
7. Recomputed from the logs: 28,480 frames; mean QP 32.33; skip 0.626; mean TU log2 5.43; intra PU 3.1%; 48 frames with
   deblocking off have zero boundary strengths.
8. ROADMAPS.md section 2 records the export type and the single-thread constraint.

Non-blocking notes (to fix in the next patch revision):
- A stale comment in hevcdec.c near hevc_mark_tu_log2 still says "Unconditional" (it is gated now).
- frame_threads_check.txt is annotated, not raw output, and the probe ignores avcodec_open2 and send errors in that
  test program.

Verdict: ALIGNED.
