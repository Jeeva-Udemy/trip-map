// Trip video maker for the web version: RGBA frames from Flutter -> H.264 (WebCodecs) -> MP4 (mp4-muxer).
// Copied into web/ and loaded from index.html by tool/setup_platforms.sh.
(function () {
  let enc = null, mux = null, n = 0, fps = 30, w = 0, h = 0, failed = null;

  async function start(W, H, FPS, bitrate) {
    if (typeof VideoEncoder === 'undefined' || typeof VideoFrame === 'undefined') return false;
    const M = await import('https://cdn.jsdelivr.net/npm/mp4-muxer@5.2.2/+esm');
    w = W; h = H; fps = FPS; n = 0; failed = null;
    let codec = null;
    for (const c of ['avc1.640028', 'avc1.4d0028', 'avc1.42002a', 'avc1.42001f']) {
      try {
        const s = await VideoEncoder.isConfigSupported({ codec: c, width: W, height: H, bitrate: bitrate, framerate: FPS });
        if (s.supported) { codec = c; break; }
      } catch (e) { /* try the next one */ }
    }
    if (!codec) return false;
    mux = new M.Muxer({
      target: new M.ArrayBufferTarget(),
      video: { codec: 'avc', width: W, height: H, frameRate: FPS },
      fastStart: 'in-memory'
    });
    enc = new VideoEncoder({
      output: (chunk, meta) => mux.addVideoChunk(chunk, meta),
      error: (e) => { failed = e; }
    });
    enc.configure({ codec: codec, width: W, height: H, bitrate: bitrate, framerate: FPS, avc: { format: 'avc' } });
    return true;
  }

  async function add(rgba) {
    if (failed) throw failed;
    while (enc.encodeQueueSize > 4) await new Promise((r) => setTimeout(r, 4));
    const f = new VideoFrame(rgba, {
      format: 'RGBA', codedWidth: w, codedHeight: h,
      timestamp: Math.round(n * 1e6 / fps), duration: Math.round(1e6 / fps)
    });
    enc.encode(f, { keyFrame: n % (fps * 2) === 0 });
    f.close();
    n++;
  }

  async function finish(name) {
    await enc.flush();
    if (failed) throw failed;
    mux.finalize();
    const blob = new Blob([mux.target.buffer], { type: 'video/mp4' });
    try { enc.close(); } catch (e) { }
    enc = null; mux = null;
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url; a.download = name;
    document.body.appendChild(a); a.click(); a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 120000);
    return url;
  }

  function cancel() {
    try { if (enc) enc.close(); } catch (e) { }
    enc = null; mux = null;
  }

  window.tgVideo = { start, add, finish, cancel };
})();
