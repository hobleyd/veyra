// Draws the effects with WebGL 2, as VisualizerRenderer.swift does with Metal:
// to an offscreen texture that the next frame reads back, then to the screen.
"use strict";

const VEYRA_VERTEX = `#version 300 es
uniform float flip;
out vec2 uv;
void main() {
    uv = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));
    gl_Position = vec4(uv.x * 2.0 - 1.0, (uv.y * 2.0 - 1.0) * flip, 0.0, 1.0);
}`;

const VEYRA_SCREEN = `#version 300 es
precision highp float;
uniform sampler2D picture;
in vec2 uv;
out vec4 result;
void main() {
    float edge = length(uv - vec2(0.5));
    result = vec4(textureLod(picture, uv, 0.0).rgb * (1.0 - 0.45 * smoothstep(0.35, 0.75, edge)), 1.0);
}`;

class Renderer {
  constructor(canvas) {
    const gl = canvas.getContext("webgl2", { alpha: false, antialias: false });
    if (!gl) throw new Error("no WebGL 2");
    this.gl = gl;
    this.canvas = canvas;
    this.effects = this.program(VEYRA_EFFECTS, ["photoA", "photoB", "lastFrame"]);
    this.screen = this.program(VEYRA_SCREEN, ["picture"]);
    this.places = VEYRA_UNIFORMS.map((name) => [name, gl.getUniformLocation(this.effects, "u." + name)]);
    this.frame = 0;
    this.offscreen = [];
    gl.bindVertexArray(gl.createVertexArray());
  }

  program(fragment, samplers) {
    const gl = this.gl;
    const program = gl.createProgram();
    for (const [type, source] of [[gl.VERTEX_SHADER, VEYRA_VERTEX], [gl.FRAGMENT_SHADER, fragment]]) {
      const shader = gl.createShader(type);
      gl.shaderSource(shader, source);
      gl.compileShader(shader);
      if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(shader));
      gl.attachShader(program, shader);
    }
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(program));
    gl.useProgram(program);
    samplers.forEach((name, unit) => gl.uniform1i(gl.getUniformLocation(program, name), unit));
    program.flip = gl.getUniformLocation(program, "flip");
    return program;
  }

  texture(wrap) {
    const gl = this.gl;
    const texture = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, texture);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, wrap);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, wrap);
    return texture;
  }

  // A photo (an <img>), or black for nothing.
  picture(image) {
    const gl = this.gl;
    const texture = this.texture(gl.MIRRORED_REPEAT);
    if (image) {
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, image);
    } else {
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array([0, 0, 0, 255]));
    }
    return { texture, aspect: image ? image.naturalWidth / image.naturalHeight : 1 };
  }

  free(picture) { this.gl.deleteTexture(picture.texture); }

  // Chromecasts vary a lot in speed, so the size drawn at is changeable.
  resize(width, height) {
    const gl = this.gl;
    this.canvas.width = width;
    this.canvas.height = height;
    for (const old of this.offscreen) { gl.deleteTexture(old.texture); gl.deleteFramebuffer(old.buffer); }
    this.offscreen = [0, 1].map(() => {
      const texture = this.texture(gl.CLAMP_TO_EDGE);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, width, height, 0, gl.RGBA, gl.UNSIGNED_BYTE, null);
      const buffer = gl.createFramebuffer();
      gl.bindFramebuffer(gl.FRAMEBUFFER, buffer);
      gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, texture, 0);
      return { texture, buffer };
    });
  }

  bind(unit, texture) { this.gl.activeTexture(this.gl.TEXTURE0 + unit); this.gl.bindTexture(this.gl.TEXTURE_2D, texture); }

  draw(uniforms, pictureA, pictureB) {
    const gl = this.gl;
    const target = this.offscreen[this.frame % 2];
    const last = this.offscreen[(this.frame + 1) % 2];
    gl.viewport(0, 0, this.canvas.width, this.canvas.height);

    gl.bindFramebuffer(gl.FRAMEBUFFER, target.buffer);
    gl.useProgram(this.effects);
    for (const [name, place] of this.places) gl.uniform1f(place, uniforms[name]);
    gl.uniform1f(this.effects.flip, 1);
    this.bind(0, pictureA.texture);
    this.bind(1, (pictureB || pictureA).texture);
    this.bind(2, last.texture);
    gl.drawArrays(gl.TRIANGLES, 0, 3);

    // The screen's rows run bottom to top, the textures' top to bottom.
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.useProgram(this.screen);
    gl.uniform1f(this.screen.flip, -1);
    this.bind(0, target.texture);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    this.frame += 1;
  }
}
