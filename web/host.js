// The browser host of a game's wasm module: WebGL2, WebAudio, keyboard and pointer.
//
// The game batches its sprites, shapes and text in its own memory (src/gfx/renderer.zig)
// and writes commands into a buffer there; at `flush` the generated decoder (bridge_gen.js,
// from src/bridge/schema.zig) runs each one on the host object `h` below. A frame is
// `clear`, `geometry` (where the vertices and indices are) and a few `draw`s, each with up
// to 8 textures, so the host makes one upload and a handful of GL calls a frame. Only calls
// that return a value are wasm imports (textureLoad, fontLoad, soundLoad, randomSeed, log).
// Input goes the other way: before each frame the host writes the pointer, the held keys
// and buttons, and the events since the last frame into the module's input buffer.
//
// What it does that a renderer library would otherwise give: multi-texture batching,
// premultiplied alpha (no dark fringes on filtered edges), MSAA, a canvas sized for the
// device pixel ratio and kept in step with the window, a mipmapped text atlas, and
// recovery from a lost WebGL context.
(function () {
  "use strict";

  const SLOTS = 8;
  const VERTEX_BYTES = 24;
  const IMAGE_EXT = /\.(png|jpe?g|gif|webp)$/i;
  const SOUND_EXT = /\.(wav|ogg|mp3)$/i;
  const FONT = "600 64px system-ui, -apple-system, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif";

  const VS = `#version 300 es
in vec2 a_pos;
in vec2 a_uv;
in vec4 a_col;
in uint a_slot;
uniform vec2 u_res;
out vec2 v_uv;
out vec4 v_col;
flat out uint v_slot;
void main() {
  v_uv = a_uv;
  v_col = vec4(a_col.rgb * a_col.a, a_col.a); // premultiplied
  v_slot = a_slot;
  gl_Position = vec4(a_pos.x / u_res.x * 2.0 - 1.0, 1.0 - a_pos.y / u_res.y * 2.0, 0.0, 1.0);
}`;

  // GLSL ES 3.0 indexes a sampler array only by a constant, hence the chain.
  const FS = `#version 300 es
precision mediump float;
in vec2 v_uv;
in vec4 v_col;
flat in uint v_slot;
uniform sampler2D u_tex[${SLOTS}];
out vec4 o_col;
vec4 texel() {
${Array.from({ length: SLOTS }, (_, i) => `  ${i ? "else " : ""}if (v_slot == ${i}u) return texture(u_tex[${i}], v_uv);`).join("\n")}
  return vec4(1.0);
}
void main() { o_col = texel() * v_col; }`;

  // --- drawing ------------------------------------------------------------------

  function makeRenderer(canvas) {
    let gl = null;
    let prog, uRes, vbo, ibo, vao;
    const textures = []; // handle -> { source, w, h, smooth, tex }
    let lost = false;
    const stats = { draws: 0, frames: 0 };

    function compile(type, src) {
      const s = gl.createShader(type);
      gl.shaderSource(s, src);
      gl.compileShader(s);
      if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error("shader: " + gl.getShaderInfoLog(s));
      return s;
    }

    function upload(t, pixels) {
      t.tex = gl.createTexture();
      gl.bindTexture(gl.TEXTURE_2D, t.tex);
      gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, true);
      if (t.raw) {
        // Pixels from the game: not kept, so after a lost context such a texture is blank.
        gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, t.w, t.h, 0, gl.RGBA, gl.UNSIGNED_BYTE, pixels || null);
      } else {
        gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, t.source);
      }
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
      if (t.smooth) {
        gl.generateMipmap(gl.TEXTURE_2D);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
      } else {
        const f = t.linear ? gl.LINEAR : gl.NEAREST;
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, f);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, f);
      }
    }

    // Everything the GPU holds, made again after a lost context.
    function setup() {
      gl = canvas.getContext("webgl2", { antialias: true, alpha: false, premultipliedAlpha: true, preserveDrawingBuffer: false });
      if (!gl) throw new Error("WebGL2 is not available");
      prog = gl.createProgram();
      gl.attachShader(prog, compile(gl.VERTEX_SHADER, VS));
      gl.attachShader(prog, compile(gl.FRAGMENT_SHADER, FS));
      gl.linkProgram(prog);
      if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) throw new Error("program: " + gl.getProgramInfoLog(prog));
      gl.useProgram(prog);
      uRes = gl.getUniformLocation(prog, "u_res");
      gl.uniform1iv(gl.getUniformLocation(prog, "u_tex"), Array.from({ length: SLOTS }, (_, i) => i));

      vao = gl.createVertexArray();
      gl.bindVertexArray(vao);
      vbo = gl.createBuffer();
      ibo = gl.createBuffer();
      gl.bindBuffer(gl.ARRAY_BUFFER, vbo);
      gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, ibo);
      const at = (name) => gl.getAttribLocation(prog, name);
      gl.enableVertexAttribArray(at("a_pos"));
      gl.vertexAttribPointer(at("a_pos"), 2, gl.FLOAT, false, VERTEX_BYTES, 0);
      gl.enableVertexAttribArray(at("a_uv"));
      gl.vertexAttribPointer(at("a_uv"), 2, gl.FLOAT, false, VERTEX_BYTES, 8);
      gl.enableVertexAttribArray(at("a_col"));
      gl.vertexAttribPointer(at("a_col"), 4, gl.UNSIGNED_BYTE, true, VERTEX_BYTES, 16);
      gl.enableVertexAttribArray(at("a_slot"));
      gl.vertexAttribIPointer(at("a_slot"), 1, gl.UNSIGNED_BYTE, VERTEX_BYTES, 20);

      gl.enable(gl.BLEND);
      for (const t of textures) if (t) upload(t);
    }

    canvas.addEventListener("webglcontextlost", (e) => {
      e.preventDefault();
      lost = true;
    });
    canvas.addEventListener("webglcontextrestored", () => {
      setup();
      lost = false;
    });
    setup();

    const freeHandles = [];
    function register(t, pixels) {
      const id = freeHandles.length ? freeHandles.pop() : textures.length;
      textures[id] = t;
      if (!lost) upload(t, pixels);
      return id;
    }

    function addTexture(source, w, h, smooth) {
      return register({ source, w, h, smooth }, null);
    }

    // A texture from straight RGBA8 pixels (a view of the game's memory, copied by the upload).
    function addPixels(pixels, w, h, linear) {
      const t = { raw: true, w, h, smooth: false, linear };
      return register(t, pixels);
    }

    // Handle 0: the 1x1 white texture shapes sample.
    const white = document.createElement("canvas");
    white.width = white.height = 1;
    const wc = white.getContext("2d");
    wc.fillStyle = "#fff";
    wc.fillRect(0, 0, 1, 1);
    addTexture(white, 1, 1, false);

    let memory = null;
    let cssW = 1, cssH = 1;

    return {
      stats,
      attach(mem) {
        memory = mem;
      },
      addTexture,
      addPixels,
      textureRelease(id) {
        const t = textures[id];
        if (id <= 0 || !t) return;
        if (!lost && t.tex) gl.deleteTexture(t.tex);
        textures[id] = null;
        freeHandles.push(id);
      },
      // Sizes the drawing buffer for the canvas's CSS size and the pixel ratio; returns the
      // CSS size, which is what the game draws in.
      fit() {
        const dpr = window.devicePixelRatio || 1;
        cssW = Math.max(1, canvas.clientWidth);
        cssH = Math.max(1, canvas.clientHeight);
        const w = Math.round(cssW * dpr), h = Math.round(cssH * dpr);
        if (canvas.width !== w || canvas.height !== h) {
          canvas.width = w;
          canvas.height = h;
        }
        return [cssW, cssH];
      },
      get lost() {
        return lost;
      },
      clear(c) {
        if (lost) return;
        stats.frames++;
        stats.draws = 0;
        gl.viewport(0, 0, canvas.width, canvas.height);
        gl.uniform2f(uRes, cssW, cssH);
        gl.clearColor((c >>> 24) / 255, ((c >>> 16) & 255) / 255, ((c >>> 8) & 255) / 255, 1);
        gl.clear(gl.COLOR_BUFFER_BIT);
      },
      geometry(vptr, vbytes, iptr, ibytes) {
        if (lost) return;
        gl.bufferData(gl.ARRAY_BUFFER, new Uint8Array(memory.buffer, vptr, vbytes), gl.STREAM_DRAW);
        gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, new Uint8Array(memory.buffer, iptr, ibytes), gl.STREAM_DRAW);
      },
      draw(blend, first, count, slots) {
        if (lost) return;
        for (let i = 0; i < SLOTS; i++) {
          const t = textures[slots[i]] || textures[0];
          gl.activeTexture(gl.TEXTURE0 + i);
          gl.bindTexture(gl.TEXTURE_2D, t.tex);
        }
        if (blend === 1) gl.blendFunc(gl.ONE, gl.ONE);
        else gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
        gl.drawElements(gl.TRIANGLES, count, gl.UNSIGNED_SHORT, first * 2);
        stats.draws++;
      },
      // The pixel at CSS (x, y) of what was just drawn, as [r, g, b] (for tests).
      pixel(x, y) {
        const dpr = canvas.width / cssW;
        const out = new Uint8Array(4);
        gl.readPixels(Math.round(x * dpr), canvas.height - 1 - Math.round(y * dpr), 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, out);
        return [out[0], out[1], out[2]];
      },
    };
  }

  // The text atlas: printable ASCII in a grid, drawn once with Canvas2D, white on clear.
  function makeFontAtlas() {
    const px = 64, cols = 16, rows = 6;
    const probe = document.createElement("canvas").getContext("2d");
    probe.font = FONT;
    const advance = [];
    let maxAdv = 0;
    for (let c = 32; c <= 126; c++) {
      const w = probe.measureText(String.fromCharCode(c)).width;
      advance.push(w);
      maxAdv = Math.max(maxAdv, w);
    }
    const cellW = Math.ceil(maxAdv) + 4, cellH = Math.ceil(px * 1.3);
    const canvas = document.createElement("canvas");
    canvas.width = cols * cellW;
    canvas.height = rows * cellH;
    const ctx = canvas.getContext("2d");
    ctx.font = FONT;
    ctx.fillStyle = "#fff";
    ctx.textBaseline = "top";
    for (let c = 32; c <= 126; c++) {
      const g = c - 32;
      ctx.fillText(String.fromCharCode(c), (g % cols) * cellW, Math.floor(g / cols) * cellH + px * 0.1);
    }
    return { canvas, px, cellW, cellH, cols, advance };
  }

  // --- sound --------------------------------------------------------------------

  function makeAudio() {
    const ctx = new (window.AudioContext || window.webkitAudioContext)();
    const buffers = []; // handle -> AudioBuffer
    const voices = new Map(); // handle -> Set of { src, gain, pan, id }
    const byId = new Map(); // Sound.playVoice handle -> its voice, until it ends
    const stats = { plays: 0, decoded: 0, voices: 0, voicePlays: 0 };
    // Sound.fromBytes handles still decoding that were asked to play: handle -> { vol, loop, at, id, pan }.
    const waiting = new Map();
    const LATE_MS = 1500;

    // A voice of handle `h`: buffer -> gain -> (stereo panner) -> out. `id` is the game's
    // number of a Sound.playVoice voice (-1 for play and loop). WebKit before 14.1 has no
    // StereoPannerNode: its voices play centred.
    function start(h, vol, loop, id = -1, pan = 0) {
      const buffer = buffers[h];
      if (buffer === null) waiting.set(h, { vol, loop, at: performance.now(), id, pan });
      if (!buffer) return;
      stats.plays++;
      const src = ctx.createBufferSource();
      src.buffer = buffer;
      src.loop = loop;
      const gain = ctx.createGain();
      gain.gain.value = vol;
      let panner = null;
      if (id >= 0 && ctx.createStereoPanner) {
        panner = ctx.createStereoPanner();
        panner.pan.value = pan;
        src.connect(gain).connect(panner).connect(ctx.destination);
      } else src.connect(gain).connect(ctx.destination);
      const v = { src, gain, panner, id };
      if (!voices.has(h)) voices.set(h, new Set());
      voices.get(h).add(v);
      if (id >= 0) {
        byId.set(id, v);
        stats.voicePlays++;
      }
      stats.voices = byId.size;
      src.onended = () => {
        voices.get(h).delete(v);
        forget(v);
      };
      src.start();
    }

    function forget(v) {
      if (v.id >= 0 && byId.get(v.id) === v) byId.delete(v.id);
      v.src.disconnect();
      stats.voices = byId.size;
    }

    function stop(h) {
      waiting.delete(h);
      const set = voices.get(h);
      if (!set) return;
      for (const v of set) {
        v.src.onended = null;
        try { v.src.stop(); } catch (_) {}
        forget(v);
      }
      set.clear();
    }

    // A voice still waiting for its sound to decode: its entry in `waiting`.
    function waitingVoice(id) {
      for (const w of waiting.values()) if (w.id === id) return w;
      return null;
    }

    return {
      stats,
      async addSound(bytes) {
        buffers.push(await ctx.decodeAudioData(bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength)));
        return buffers.length - 1;
      },
      // Sound.fromBytes: the handle is taken at once and is silent until the bytes decode.
      addSoundFromBytes(bytes) {
        const h = buffers.length;
        buffers.push(null);
        ctx.decodeAudioData(bytes.buffer).then(
          (b) => {
            // Released while decoding: the slot stays empty.
            if (buffers[h] !== null) return;
            buffers[h] = b;
            stats.decoded++;
            const w = waiting.get(h);
            waiting.delete(h);
            if (w && (w.loop || performance.now() - w.at < LATE_MS)) start(h, w.vol, w.loop, w.id, w.pan);
          },
          () => { buffers[h] = undefined; waiting.delete(h); }
        );
        return h;
      },
      soundRelease(h) {
        stop(h);
        buffers[h] = undefined;
      },
      // Browsers start audio suspended until the page gets a gesture.
      resume() {
        if (ctx.state !== "running") ctx.resume();
      },
      soundPlay: (h, vol) => start(h, vol, false),
      soundLoop: (h, vol) => start(h, vol, true),
      soundStop: stop,
      soundSetVolume(h, vol) {
        for (const v of voices.get(h) || []) v.gain.gain.value = vol;
      },
      voicePlay: (h, id, vol, pan) => start(h, vol, false, id, pan),
      // A voice that has ended (or never played) is no longer known: nothing happens.
      voiceSet(id, vol, pan) {
        const v = byId.get(id);
        if (v) {
          v.gain.gain.value = vol;
          if (v.panner) v.panner.pan.value = pan;
          return;
        }
        const w = waitingVoice(id);
        if (w) { w.vol = vol; w.pan = pan; }
      },
      voiceStop(id) {
        const v = byId.get(id);
        if (v) {
          v.src.onended = null;
          try { v.src.stop(); } catch (_) {}
          for (const set of voices.values()) set.delete(v);
          forget(v);
          return;
        }
        for (const [h, w] of waiting) if (w.id === id) waiting.delete(h);
      },
    };
  }

  // --- page ---------------------------------------------------------------------

  // The whole page full screen, or back. A browser without the API (or a desktop WebView that
  // refuses it) leaves the page as it is.
  function toggleFullscreen() {
    const d = document;
    if (d.fullscreenElement) {
      d.exitFullscreen?.().catch(() => {});
    } else {
      d.documentElement.requestFullscreen?.({ navigationUI: "hide" }).catch(() => {});
    }
  }

  // --- input --------------------------------------------------------------------

  // KeyboardEvent.code -> GLFW key number (what the games' Key constants are).
  const NAMED_KEYS = {
    Space: 32, Quote: 39, Comma: 44, Minus: 45, Period: 46, Slash: 47, Semicolon: 59, Equal: 61,
    BracketLeft: 91, Backslash: 92, BracketRight: 93, Backquote: 96,
    Escape: 256, Enter: 257, NumpadEnter: 257, Tab: 258, Backspace: 259, Insert: 260, Delete: 261,
    ArrowRight: 262, ArrowLeft: 263, ArrowDown: 264, ArrowUp: 265,
    PageUp: 266, PageDown: 267, Home: 268, End: 269, CapsLock: 280,
    NumpadDecimal: 330, NumpadDivide: 331, NumpadMultiply: 332, NumpadSubtract: 333, NumpadAdd: 334,
    ShiftLeft: 340, ControlLeft: 341, AltLeft: 342, MetaLeft: 343,
    ShiftRight: 344, ControlRight: 345, AltRight: 346, MetaRight: 347,
  };

  function glfwKey(code) {
    if (code.length === 4 && code.startsWith("Key")) return code.charCodeAt(3);
    if (code.length === 6 && code.startsWith("Digit")) return code.charCodeAt(5);
    if (code.length === 7 && code.startsWith("Numpad") && code[6] >= "0" && code[6] <= "9") return 320 + (code.charCodeAt(6) - 48);
    const f = /^F(\d+)$/.exec(code);
    if (f && +f[1] >= 1 && +f[1] <= 12) return 289 + +f[1];
    return NAMED_KEYS[code] || 0;
  }

  // Keys the page must not act on while a game is playing (scrolling, tabbing away, help).
  const GAME_KEYS = new Set([32, 258, 257, 259, 261, 262, 263, 264, 265, 266, 267, 268, 269, 290, 291, 292, 293, 295, 296, 297, 298, 299]);
  const EV_KEY_DOWN = 1, EV_KEY_UP = 2, EV_POINTER_DOWN = 3, EV_POINTER_UP = 4, EV_WHEEL = 5, EV_TEXT = 6, EV_COVER_CLOSED = 7;

  // The input buffer's words (see engine/input.zig `decode`): the pointer, the buttons and
  // modifiers held, the held keys, and the events (kind, a, b, c) since the last frame.
  function makeInput(canvas, onGesture) {
    const held = new Set();
    let events = [];
    let px = 0, py = 0, buttons = 0, mods = 0;
    const f32 = new Float32Array(1), u32 = new Uint32Array(f32.buffer);
    const bits = (v) => ((f32[0] = v), u32[0]);
    const track = (e) => {
      mods = (e.shiftKey ? 1 : 0) | (e.ctrlKey ? 2 : 0) | (e.altKey ? 4 : 0);
    };
    const place = (e) => {
      const r = canvas.getBoundingClientRect();
      px = e.clientX - r.left;
      py = e.clientY - r.top;
    };
    // PointerEvent.button (0 main, 1 middle, 2 secondary) -> the kit's Button (left, right, middle).
    const BUTTON = [0, 2, 1];
    addEventListener("keydown", (e) => {
      onGesture();
      track(e);
      if (e.metaKey) return;
      const k = glfwKey(e.code);
      if (k) {
        if (GAME_KEYS.has(k)) e.preventDefault();
        if (!e.repeat) events.push(EV_KEY_DOWN, k, 0, 0);
        held.add(k);
      }
      // Typed characters: one codepoint, not a shortcut (AltGr arrives as ctrl+alt).
      if ([...e.key].length === 1 && (!e.ctrlKey || e.altKey)) events.push(EV_TEXT, e.key.codePointAt(0), 0, 0);
    });
    addEventListener("keyup", (e) => {
      track(e);
      const k = glfwKey(e.code);
      if (!k) return;
      held.delete(k);
      events.push(EV_KEY_UP, k, 0, 0);
    });
    canvas.addEventListener("pointermove", (e) => {
      track(e);
      place(e);
      buttons = e.buttons & 7;
    });
    canvas.addEventListener("pointerdown", (e) => {
      onGesture();
      track(e);
      place(e);
      buttons = e.buttons & 7;
      try { canvas.setPointerCapture(e.pointerId); } catch (_) {}
      if (e.button <= 2) events.push(EV_POINTER_DOWN, bits(px), bits(py), BUTTON[e.button]);
    });
    canvas.addEventListener("pointerup", (e) => {
      track(e);
      place(e);
      buttons = e.buttons & 7;
      if (e.button <= 2) events.push(EV_POINTER_UP, bits(px), bits(py), BUTTON[e.button]);
    });
    canvas.addEventListener("pointercancel", () => {
      buttons = 0;
    });
    canvas.addEventListener("wheel", (e) => {
      e.preventDefault();
      track(e);
      place(e);
      // Notches, positive away from the user: a mouse notch is 100 px (or 3 lines).
      const notches = e.deltaMode === 1 ? -e.deltaY / 3 : e.deltaMode === 2 ? -e.deltaY : -e.deltaY / 100;
      events.push(EV_WHEEL, bits(notches), 0, 0);
    }, { passive: false });
    canvas.addEventListener("contextmenu", (e) => e.preventDefault());
    // game.html's cover closing, sent from inside its play button's click: a gesture, so
    // the audio resumes here, and the game hears of it.
    addEventListener("gk-cover-closed", () => {
      onGesture();
      events.push(EV_COVER_CLOSED, 0, 0, 0);
    });
    addEventListener("blur", () => {
      held.clear();
      buttons = 0;
      mods = 0;
    });
    return {
      write(words) {
        const HEADER = 6, maxHeld = 32;
        let i = HEADER;
        const keys = [...held].slice(0, maxHeld);
        for (const k of keys) words[i++] = k;
        const n = Math.min(events.length / 4, Math.floor((words.length - i) / 4));
        for (let j = 0; j < n * 4; j++) words[i++] = events[j];
        words[0] = bits(px);
        words[1] = bits(py);
        words[2] = buttons;
        words[3] = mods;
        words[4] = keys.length;
        words[5] = n;
        events = events.slice(n * 4); // what did not fit waits for the next frame
      },
    };
  }

  // --- the game -----------------------------------------------------------------

  async function start({ canvas, wasm, assets, name, onReady }) {
    const r = makeRenderer(canvas);
    const audio = makeAudio();
    // A game drawing its own cursor sprite hides the system one over the canvas.
    const cursorHidden = (hidden) => {
      canvas.style.cursor = hidden ? "none" : "";
    };
    const h = { ...r, ...audio, clear: r.clear, geometry: r.geometry, draw: r.draw, toggleFullscreen, cursorHidden };

    // Every asset is fetched and decoded before the module starts, so its loads are
    // synchronous lookups.
    const storagePrefix = "gk:" + (name || "game") + ":";
    const storageGet = (key) => {
      try {
        return localStorage.getItem(storagePrefix + key);
      } catch (_) {
        return null;
      }
    };
    const toBase64 = (bytes) => {
      let bin = "";
      for (let i = 0; i < bytes.length; i += 0x8000) bin += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
      return btoa(bin);
    };
    const handles = new Map();
    await Promise.all(
      assets.map(async (path) => {
        const res = await fetch(path);
        if (!res.ok) throw new Error("missing asset " + path);
        const bytes = new Uint8Array(await res.arrayBuffer());
        if (IMAGE_EXT.test(path)) {
          const bmp = await createImageBitmap(new Blob([bytes]), { premultiplyAlpha: "none" });
          handles.set(path, { id: r.addTexture(bmp, bmp.width, bmp.height, false), w: bmp.width, h: bmp.height });
        } else if (SOUND_EXT.test(path)) {
          handles.set(path, { id: await audio.addSound(bytes) });
        }
      })
    );
    const font = makeFontAtlas();
    const fontId = r.addTexture(font.canvas, font.canvas.width, font.canvas.height, true);

    let memory = null;
    const utf8 = new TextDecoder();
    const str = (ptr, len) => utf8.decode(new Uint8Array(memory.buffer, ptr, len));
    const env = {
      flush: (ptr, len) => OrbitBridge.decode(h, memory.buffer, ptr, len),
      textureLoad(ptr, len, sizePtr) {
        const t = handles.get(str(ptr, len));
        if (!t || t.w === undefined) return -1;
        new Uint32Array(memory.buffer, sizePtr, 2).set([t.w, t.h]);
        return t.id;
      },
      textureFromPixels(ptr, w, hh, linear) {
        if (w === 0 || hh === 0 || w > 4096 || hh > 4096) return -1;
        return r.addPixels(new Uint8Array(memory.buffer, ptr, w * hh * 4), w, hh, linear !== 0);
      },
      fontLoad(infoPtr) {
        const f = new Float32Array(memory.buffer, infoPtr, 6 + 95);
        f.set([font.px, font.cellW, font.cellH, font.cols, font.canvas.width, font.canvas.height]);
        f.set(font.advance, 6);
        return fontId;
      },
      soundLoad(ptr, len) {
        const s = handles.get(str(ptr, len));
        return s && s.w === undefined ? s.id : -1;
      },
      // A copy of the bytes: decodeAudioData detaches the buffer it is given.
      soundFromBytes: (ptr, len) => audio.addSoundFromBytes(new Uint8Array(memory.buffer, ptr, len).slice()),
      // File.fetch: the bytes go straight into memory the game allocated for them.
      fileFetch(id, ptr, len, cached) {
        const path = str(ptr, len);
        const fail = (err) => {
          console.warn("[game] fetch " + path + ": " + err);
          game.fileDone(id, 0);
        };
        // Streamed, so a game can draw a download bar (File.progress): the parts are kept
        // here and copied into the game's memory once all have come.
        const read = async (res) => {
          if (!res.ok) throw new Error("HTTP " + res.status);
          const total = Number(res.headers.get("Content-Length")) || 0;
          if (!res.body) return new Uint8Array(await res.arrayBuffer());
          const reader = res.body.getReader();
          const parts = [];
          let got = 0;
          for (;;) {
            const { done, value } = await reader.read();
            if (done) break;
            parts.push(value);
            got += value.byteLength;
            game.fileProgress(id, got, total);
          }
          if (parts.length === 1) return parts[0];
          const all = new Uint8Array(got);
          let at = 0;
          for (const p of parts) {
            all.set(p, at);
            at += p.byteLength;
          }
          return all;
        };
        // File.fetchCached: Cache Storage first; a miss is fetched, then stored, and the
        // copies of the same path under another version (query) are dropped.
        const load = async () => {
          if (!cached || !self.caches) return read(await fetch(path));
          let cache = null;
          try {
            cache = await caches.open("gamekit-files");
          } catch (_) {}
          if (!cache) return read(await fetch(path));
          const url = new URL(path, location.href);
          const hit = await cache.match(url.href);
          if (hit) return read(hit);
          const bytes = await read(await fetch(path));
          try {
            for (const k of await cache.keys()) {
              const u = new URL(k.url);
              if (u.pathname === url.pathname && u.href !== url.href) await cache.delete(k);
            }
            await cache.put(url.href, new Response(bytes, { headers: { "Content-Length": String(bytes.byteLength) } }));
          } catch (err) {
            console.warn("[game] cache " + path + ": " + err);
          }
          return bytes;
        };
        load()
          .then((bytes) => {
            const at = game.fileAlloc(id, bytes.byteLength);
            if (bytes.byteLength > 0 && at === 0) return fail("out of memory");
            new Uint8Array(memory.buffer, at, bytes.byteLength).set(bytes);
            game.fileDone(id, 1);
          })
          .catch(fail);
      },
      // Storage: localStorage, base64, under a prefix apart for each game. A save the
      // browser refuses (storage off or full) returns 0.
      storageSave(kp, kl, vp, vl) {
        const value = toBase64(new Uint8Array(memory.buffer, vp, vl));
        try {
          localStorage.setItem(storagePrefix + str(kp, kl), value);
        } catch (_) {
          return 0;
        }
        return 1;
      },
      storageSize(kp, kl) {
        const b64 = storageGet(str(kp, kl));
        if (b64 === null) return -1;
        const n = b64.length, pad = b64.endsWith("==") ? 2 : b64.endsWith("=") ? 1 : 0;
        return (n / 4) * 3 - pad;
      },
      storageRead(kp, kl, dst) {
        const b64 = storageGet(str(kp, kl));
        if (b64 === null) return 0;
        const bin = atob(b64);
        const out = new Uint8Array(memory.buffer, dst, bin.length);
        for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
        return 1;
      },
      randomSeed: () => (Math.random() * 2 ** 32) >>> 0,
      log: (ptr, len) => console.log("[game] " + str(ptr, len)),
    };
    const { instance } = await WebAssembly.instantiateStreaming(fetch(wasm), { env });
    const game = instance.exports;
    memory = game.memory;
    r.attach(memory);

    const input = makeInput(canvas, () => audio.resume());
    game.init();
    const inputWords = () => new Uint32Array(memory.buffer, game.inputBuffer(), game.inputWords());

    // For tests and tools: the game's numbers, the renderer's and the audio's counts, a pixel.
    const test = {
      probe: (i) => game.probe(i),
      stats: () => ({ frames: r.stats.frames, draws: r.stats.draws, plays: audio.stats.plays, voices: audio.stats.voices, voicePlays: audio.stats.voicePlays, soundsDecoded: audio.stats.decoded }),
      pixelRequests: [],
      // The colour at CSS (x, y) of the next frame drawn.
      pixel(x, y) {
        return new Promise((resolve) => test.pixelRequests.push({ x, y, resolve }));
      },
    };
    globalThis.__game = test;

    let last = performance.now();
    function frame(now) {
      const dt = Math.min((now - last) / 1000, 0.25);
      last = now;
      if (!r.lost) {
        const [w, hh] = r.fit();
        input.write(inputWords());
        game.frame(dt, w, hh);
        for (const q of test.pixelRequests.splice(0)) q.resolve(r.pixel(q.x, q.y));
      }
      requestAnimationFrame(frame);
    }
    requestAnimationFrame(frame);
    if (onReady) onReady();
  }

  globalThis.OrbitHost = { start };
})();
