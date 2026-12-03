---
name: cpp-ffmpeg-libav-and-filtergraphs
description: >-
  Guides zero-leak C++20/23 FFmpeg (libavformat, libavcodec, libavfilter,
  libswscale, libswresample, libavutil) media pipelines and CMAF/HLS transcoding:
  stateless std::unique_ptr custom deleters, avformat_open_input free-on-error
  ownership guards, CustomAvioReader (freeing reallocatable ctx->buffer without
  av_freep void** strict-aliasing UB), AVIOInterruptCB cooperative cancellation,
  AVBufferRef copy-on-write lifetimes, ordered 4-state send/receive + two-stage
  decoder/encoder nullptr EOF draining, AV_CODEC_FLAG_GLOBAL_HEADER and
  post-write_header time_base rescaling, multi-rendition AVFilterGraph (split,
  scale, ebur128, trick-play tile sprites), and FFmpeg 6/7+ AVChannelLayout +
  AVAudioFifo fixed-frame AAC slicing. Use whenever writing C++ code with FFmpeg or libav*.
---

# C++20/23 FFmpeg (`libav*`) RAII, Filtergraphs & CMAF Transcoding

Leak-free C++23 `libav*` systems engineering synthesized from **FFmpeg 6/7/8 Official Doxygen & `APIchanges`**, **ISO C++ Core Guidelines (`R.1` RAII)**, and a **7-bug post-mortem of `ffmpeg-libav-tutorial`**, empirically verified with LLVM Clang 23 (`Clang Static Analyzer`, `-Wunsafe-buffer-usage`, `clang-tidy`, and `ASan` + `UBSan` + `LSan`).

> **Scope Distinction:** Use **`cpp-ffmpeg-libav-and-filtergraphs`** whenever calling `libavformat`, `libavcodec`, `libavfilter`, `libswscale`, `libswresample`, or `libavutil` from C++. Pair with **`cpp-media-containers-and-bitstream-parsing`** for zero-dependency binary box/NALU probing, **`cpp-video-compression-color-and-abr`** for color/HDR/VBV/ABR theory, and **`cpp-hardware-video-acceleration-and-pipelines`** for direct `VideoToolbox`/`NVENC` SDKs, bounded thread queues, and `.NET` Hourglass ABIs.

## Six Mandatory `libav*` & `AVFilterGraph` Engineering Rules

1. **Wrap Every `libav*` Handle in RAII & Respect `avformat_open_input` / `AVIOContext` Quirks:**
   - Bind stateless custom deleters (`FormatInputPtr`, `FormatOutputPtr` closing `!AVFMT_NOFILE` `pb`, `CodecCtxPtr`, `FramePtr`, `PacketPtr`, `DictPtr`, `FilterGraphPtr`, `SwrPtr`, `AudioFifoPtr`).
   - **`avformat_open_input(&raw, ...)` frees `raw` on failure!** Never hold `raw` inside a `unique_ptr` across `avformat_open_input` (causes double-free); adopt into `FormatInputPtr` *only* when `rc >= 0`.
   - **`libavformat` reallocates `AVIOContext->buffer` behind your back during probing!** Co-own the `Span` state and `AVIOContext*` in a compound `CustomAvioReader` whose destructor calls `av_free(ctx_->buffer)` (never freeing the original buffer pointer, and avoiding C `av_freep(void*)` `T** -> void**` strict-aliasing UB in C++).
2. **Reset Reusable `AVFrame`/`AVPacket` Refs Per Iteration & Call `av_frame_make_writable`:**
   - Allocate `AVFrame` and `AVPacket` once outside the hot loop and attach `ScopedFrameUnref` / `ScopedPacketUnref` inside the loop body so early `continue`/`return` paths never leak `AVBufferRef` reference counts. Call `av_frame_make_writable(frame)` before mutating pixel/audio planes in-place.
3. **Set `AV_CODEC_FLAG_GLOBAL_HEADER` *Before* `avcodec_open2` & Rescale Across All Three Timebases:**
   - When `out_fmt->oformat->flags & AVFMT_GLOBALHEADER` (`MP4`, `CMAF`, `MKV`, `WebM`), set `enc_ctx->flags |= AV_CODEC_FLAG_GLOBAL_HEADER` on **`AVCodecContext` (not `AVFormatContext`!) before `avcodec_open2`** so `extradata` (`avcC`/`hvcC`) populates before `avcodec_parameters_from_context`.
   - Rescale `frame->pts` from `in_stream->time_base` → `enc_ctx->time_base` (setting `frame->pict_type = AV_PICTURE_TYPE_NONE`), and rescale `out_pkt` from `enc_ctx->time_base` → **`out_stream->time_base` *after* `avformat_write_header`** (which mutates `out_stream->time_base`, e.g., to `1/90000`!), setting `out_pkt->stream_index = out_stream->index`.
4. **Execute Ordered EOF Draining (Decoder `nullptr` → FilterGraph `nullptr` → Encoder `nullptr` → Trailer):**
   - Skipping `avcodec_send_packet(dec_ctx, nullptr)` silently drops the final 2–8 B-frames buffered in the decoder! Drain every stage to `AVERROR_EOF` in strict topological order before `av_write_trailer`.
5. **Fan Out Multi-Rendition ABR Inside One `AVFilterGraph` (`split=N` + `AV_BUFFERSRC_FLAG_KEEP_REF`):**
   - Decode once, push with `AV_BUFFERSRC_FLAG_KEEP_REF` into `buffersrc` → `split=2` → `scale` (`720p` + `480p`) → named `buffersink`s, and remember `avfilter_graph_parse_ptr` consumes/frees `AVFilterInOut*` chains (`release()` smart pointers into raw pointers and `avfilter_inout_free` any remainder).
6. **Migrate to FFmpeg 6/7+ `AVChannelLayout` & Slice Audio Through `AVAudioFifo`:**
   - Legacy `channels`/`channel_layout`, `frame->key_frame`, and `pkt_duration` are removed in FFmpeg 7+: use `AVChannelLayout` (`av_channel_layout_default` + `av_channel_layout_uninit`), `AV_FRAME_FLAG_KEY`, and `duration`. Buffer resampled PCM in `AVAudioFifo` so fixed-frame encoders (`1024`-sample AAC) never fail with `EINVAL` on `1536`-sample AC-3 or `960`-sample Opus inputs.

## Build & Verification Commands

```sh
# Verify C++23 libav* RAII, AVIOContext, send/receive & AVFilterGraph harnesses across all 9 gates
./skills/cpp-verification-and-static-analysis/scripts/verify_cpp.sh --std c++23 --safe-buffers --run \
  -- libav_raii_avio_cmaf_test.cpp avfiltergraph_abr_audiofifo_test.cpp
```

## References
- [Zero-Leak `libav*` RAII, `CustomAvioReader`, `AVIOInterruptCB` & CMAF Transcoding Pump](./references/libav-raii-send-receive-and-cmaf-remuxing.md) — 7-bug C tutorial post-mortem, RAII deleter matrix, custom in-memory I/O + cooperative abort, and ordered decode/encode/CMAF mux implementation.
- [Multi-Rendition `AVFilterGraph` (`split`), Trick-Play Sprites & FFmpeg 7+ `AVChannelLayout` / `AVAudioFifo`](./references/avfiltergraph-multi-rendition-audio-and-sprites.md) — Filtergraph patterns (`split`/`scale`, `ebur128`, `tile`), FFmpeg 5→7+ migration table, and compile-verified ABR graph + AAC `AVAudioFifo` slicer.
