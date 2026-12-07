// Trip video maker for the web version: RGBA frames + PCM sound from Flutter -> H.264 + AAC/Opus (WebCodecs)
// -> MP4 (mp4-muxer). Copied into web/ and loaded from index.html by tool/setup_platforms.sh.
(function () {
  let enc = null, aenc = null, mux = null, n = 0, fps = 30, w = 0, h = 0, failed = null, rate = 0;

  async function pickAudio(sampleRate) {
    if (!sampleRate || typeof AudioEncoder === 'undefined' || typeof AudioData === 'undefined') return null;
    for (const c of [{ codec: 'mp4a.40.2', mux: 'aac' }, { codec: 'opus', mux: 'opus' }]) {
      try {
        const s = await AudioEncoder.isConfigSupported({ codec: c.codec, sampleRate, numberOfChannels: 1, bitrate: 128000 });
        if (s.supported) return c;
      } catch (e) { /* try the next one */ }
    }
    return null;
  }

  async function start(W, H, FPS, bitrate, audioRate) {
    window.tgVideo.audio = false;
    if (typeof VideoEncoder === 'undefined' || typeof VideoFrame === 'undefined') return false;
    const M = await import('https://cdn.jsdelivr.net/npm/mp4-muxer@5.2.2/+esm');
    w = W; h = H; fps = FPS; n = 0; failed = null; rate = audioRate || 0;
    let codec = null;
    for (const c of ['avc1.640028', 'avc1.4d0028', 'avc1.42002a', 'avc1.42001f']) {
      try {
        const s = await VideoEncoder.isConfigSupported({ codec: c, width: W, height: H, bitrate: bitrate, framerate: FPS });
        if (s.supported) { codec = c; break; }
      } catch (e) { /* try the next one */ }
    }
    if (!codec) return false;
    const ac = await pickAudio(rate);
    mux = new M.Muxer({
      target: new M.ArrayBufferTarget(),
      video: { codec: 'avc', width: W, height: H, frameRate: FPS },
      audio: ac ? { codec: ac.mux, numberOfChannels: 1, sampleRate: rate } : undefined,
      firstTimestampBehavior: 'offset',
      fastStart: 'in-memory'
    });
    enc = new VideoEncoder({
      output: (chunk, meta) => mux.addVideoChunk(chunk, meta),
      error: (e) => { failed = e; }
    });
    enc.configure({ codec: codec, width: W, height: H, bitrate: bitrate, framerate: FPS, avc: { format: 'avc' } });
    aenc = null;
    if (ac) {
      try {
        aenc = new AudioEncoder({
          output: (chunk, meta) => mux.addAudioChunk(chunk, meta),
          error: (e) => { failed = e; }
        });
        aenc.configure({ codec: ac.codec, sampleRate: rate, numberOfChannels: 1, bitrate: 128000 });
        window.tgVideo.audio = true;
      } catch (e) { aenc = null; }
    }
    return true;
  }

  async function add(rgba, pcm) {
    if (failed) throw failed;
    while (enc.encodeQueueSize > 4) await new Promise((r) => setTimeout(r, 4));
    const ts = Math.round(n * 1e6 / fps);
    const f = new VideoFrame(rgba, {
      format: 'RGBA', codedWidth: w, codedHeight: h,
      timestamp: ts, duration: Math.round(1e6 / fps)
    });
    enc.encode(f, { keyFrame: n % (fps * 2) === 0 });
    f.close();
    if (aenc && pcm && pcm.byteLength >= 2) {
      const samples = new Int16Array(pcm.buffer.slice(pcm.byteOffset, pcm.byteOffset + (pcm.byteLength & ~1)));
      const a = new AudioData({
        format: 's16', sampleRate: rate, numberOfChannels: 1,
        numberOfFrames: samples.length, timestamp: ts, data: samples
      });
      aenc.encode(a);
      a.close();
    }
    n++;
  }

  async function finish(name) {
    await enc.flush();
    if (aenc) await aenc.flush();
    if (failed) throw failed;
    mux.finalize();
    const blob = new Blob([mux.target.buffer], { type: 'video/mp4' });
    try { enc.close(); } catch (e) { }
    try { if (aenc) aenc.close(); } catch (e) { }
    enc = null; aenc = null; mux = null;
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url; a.download = name;
    document.body.appendChild(a); a.click(); a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 120000);
    return url;
  }

  function cancel() {
    try { if (enc) enc.close(); } catch (e) { }
    try { if (aenc) aenc.close(); } catch (e) { }
    enc = null; aenc = null; mux = null;
  }

  window.tgVideo = { start, add, finish, cancel, audio: false };
})();
