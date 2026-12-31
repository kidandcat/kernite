/* Kernite under crossed polars.
   A small WebGL thin section: splintery laths whose colours come from the
   Michel-Levy interference series (computed below from CIE matching functions),
   and whose brightness follows sin^2(2(stage - grain axis)) as the stage turns.
   The stage turns with scroll. Without WebGL the static image stays in place. */
(() => {
  'use strict';

  const host = document.querySelector('[data-crystal]');
  if (!host) return;
  const canvas = document.createElement('canvas');
  const gl = canvas.getContext('webgl', { alpha: false, antialias: false, preserveDrawingBuffer: true });
  if (!gl) return;

  /* Interference colour for retardation 0..MAX nm between crossed polars. */
  const MAX = 1900;
  const N = 512;
  const g = (x, m, a, b) => Math.exp(-0.5 * ((x - m) / (x < m ? a : b)) ** 2);
  const cmf = (l) => [
    1.056 * g(l, 599.8, 37.9, 31) + 0.362 * g(l, 442, 16, 26.7) - 0.065 * g(l, 501.1, 20.4, 26.2),
    0.821 * g(l, 568.8, 46.9, 40.5) + 0.286 * g(l, 530.9, 16.3, 31.1),
    1.217 * g(l, 437, 11.8, 36) + 0.681 * g(l, 459, 26, 13.8),
  ];
  const lut = new Uint8Array(N * 4);
  for (let i = 0; i < N; i++) {
    const ret = (i / (N - 1)) * MAX;
    let X = 0, Y = 0, Z = 0, W = [0, 0, 0];
    for (let l = 390; l <= 700; l += 5) {
      const c = cmf(l);
      const t = Math.sin((Math.PI * ret) / l) ** 2;
      X += c[0] * t; Y += c[1] * t; Z += c[2] * t;
      W = W.map((w, k) => w + c[k]);
    }
    X = (X / W[0]) * 0.9505; Y /= W[1]; Z = (Z / W[2]) * 1.089;
    const rgb = [
      3.2406 * X - 1.5372 * Y - 0.4986 * Z,
      -0.9689 * X + 1.8758 * Y + 0.0415 * Z,
      0.0557 * X - 0.204 * Y + 1.057 * Z,
    ];
    rgb.forEach((v, k) => { lut[i * 4 + k] = 255 * Math.min(1, Math.max(0, v)) ** (1 / 2.2); });
    lut[i * 4 + 3] = 255;
  }

  const FRAG = `
precision highp float;
uniform vec2 res; uniform float view; uniform vec2 clear_; uniform float stage; uniform float narrow; uniform sampler2D lut;
float h1(vec2 p){ p=fract(p*vec2(123.34,456.21)); p+=dot(p,p+45.32); return fract(p.x*p.y); }
vec2 h2(vec2 p){ float n=h1(p); return vec2(n,h1(p+n+7.1)); }
/* nearest cell: returns id in xy, border distance in z */
vec3 cell(vec2 p, float jit){
  vec2 i=floor(p), f=fract(p), mg, mr, id; float md=9.;
  for(int y=-1;y<=1;y++) for(int x=-1;x<=1;x++){
    vec2 g=vec2(float(x),float(y)); vec2 r=g+.5+jit*(h2(i+g)-.5)-f; float d=dot(r,r);
    if(d<md){md=d;mr=r;mg=g;id=i+g;}
  }
  float e=9.;
  for(int y=-2;y<=2;y++) for(int x=-2;x<=2;x++){
    vec2 g=mg+vec2(float(x),float(y)); vec2 r=g+.5+jit*(h2(i+g)-.5)-f;
    if(dot(mr-r,mr-r)>1e-5) e=min(e,dot(.5*(mr+r),normalize(r-mr)));
  }
  return vec3(id,e);
}
void main(){
  /* one unit = the hero's height; the canvas hangs a little below it */
  vec2 uv=vec2(gl_FragCoord.x,gl_FragCoord.y-(res.y-view))/view; float asp=res.x/view;
  vec2 p=narrow>.5 ? uv*vec2(1.,1.)*1.35 : uv;
  /* sheaves */
  /* jagged, interfingering sheaf boundaries */
  mat2 J=mat2(.80,-.60,.60,.80);
  vec3 j=cell((J*p)*vec2(3.,30.),.9);
  vec2 ps=p+(h1(j.xy)-.5)*vec2(.13,.09);
  vec3 s=cell(ps*vec2(1.7,1.55)+vec2(3.7,8.2),.85);
  float sr=h1(s.xy+2.3);
  float ang=.62+(sr-.5)*1.5;
  mat2 R=mat2(cos(ang),-sin(ang),sin(ang),cos(ang));
  vec2 q=R*p; q.y+=.018*sin(q.x*5.+sr*20.);
  vec2 sc=vec2(2.1,19.+16.*h1(s.xy+5.));
  vec3 c=cell(q*sc+s.xy*13.,.95);
  float r=h1(c.xy+s.xy*3.1), r2=h1(c.xy*1.7+9.4);
  /* where is this lath's centre? (keeps the outline splintery) */
  vec2 ctr=((c.xy+.5-s.xy*13.)/sc)*R;
  vec2 cu=narrow>.5 ? ctr/1.35 : ctr;
  float edge=narrow>.5 ? (cu.y-clear_.y-.13-.10*cu.x) : (cu.x-clear_.x-.14+(cu.y-clear_.y)*.62);
  edge+=(r-.5)*.17;
  float in_=step(0.,edge);
  float ex=fract(sin(ang)*3.+r2*.16);
  float axis=ang+(r-.5)*.5;
  float I=pow(abs(sin(2.*(stage-axis))),2.4);
  /* thickness wedges out at the lath margin, giving fringes */
  float w=smoothstep(0.,.42,c.z);
  float ret=mix(120.,430.+1050.*fract(sr*3.7+r2*.42),.35+.65*w);
  ret+=70.*sin(q.x*7.+r*30.)+26.*sin(q.y*260.+r*9.);
  vec3 col=texture2D(lut,vec2(clamp(ret/1900.,0.,1.),.5)).rgb;
  col*=.05+.97*I;
  /* cleavage traces + grain boundaries */
  float cl=smoothstep(.93,1.,sin(q.y*(210.+90.*r)+r*40.+2.*sin(q.x*3.)));
  col*=1.-.38*cl*step(.35,r2);
  col*=smoothstep(.0,.05,c.z);
  col*=0.93+.14*h1(floor(gl_FragCoord.xy)*.713);
  float lone=in_;
  vec3 bg=vec3(.043,.039,.051);
  gl_FragColor=vec4(mix(bg,max(col,bg*.8),lone),1.);
}`;
  const VERT = 'attribute vec2 a; void main(){ gl_Position=vec4(a,0.,1.); }';
  const prog = gl.createProgram();
  for (const [type, src] of [[gl.VERTEX_SHADER, VERT], [gl.FRAGMENT_SHADER, FRAG]]) {
    const sh = gl.createShader(type);
    gl.shaderSource(sh, src);
    gl.compileShader(sh);
    if (!gl.getShaderParameter(sh, gl.COMPILE_STATUS)) { console.warn(gl.getShaderInfoLog(sh)); return; }
    gl.attachShader(prog, sh);
  }
  gl.linkProgram(prog);
  if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) return;
  gl.useProgram(prog);
  gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
  gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
  gl.enableVertexAttribArray(0);
  gl.bindAttribLocation(prog, 0, 'a');
  gl.vertexAttribPointer(gl.getAttribLocation(prog, 'a'), 2, gl.FLOAT, false, 0, 0);
  gl.bindTexture(gl.TEXTURE_2D, gl.createTexture());
  gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, N, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, lut);
  for (const [k, v] of [[gl.TEXTURE_MIN_FILTER, gl.LINEAR], [gl.TEXTURE_MAG_FILTER, gl.LINEAR],
    [gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE]]) gl.texParameteri(gl.TEXTURE_2D, k, v);
  const u = (n) => gl.getUniformLocation(prog, n);
  const uRes = u('res'), uStage = u('stage'), uNarrow = u('narrow'), uView = u('view'), uClear = u('clear_');

  const REST = 0.18;
  const still = matchMedia('(prefers-reduced-motion: reduce)');
  let queued = false;
  function draw() {
    queued = false;
    const turn = still.matches ? 0 : (scrollY / host.offsetHeight) * 1.1;
    gl.uniform1f(uStage, REST + turn);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
  }
  const queue = () => { if (!queued) { queued = true; requestAnimationFrame(draw); } };
  function size() {
    const { width, height } = host.getBoundingClientRect();
    const dpr = Math.min(Math.max(devicePixelRatio || 1, 1.5), 2);
    canvas.width = Math.round(width * dpr);
    canvas.height = Math.round(height * dpr);
    gl.viewport(0, 0, canvas.width, canvas.height);
    gl.uniform2f(uRes, canvas.width, canvas.height);
    gl.uniform1f(uView, host.parentElement.offsetHeight * (canvas.height / height));
    /* keep the splinters clear of the headline */
    const tall = host.parentElement.offsetHeight;
    const box = host.getBoundingClientRect();
    const h1 = document.querySelector('h1').getBoundingClientRect();
    const range = document.createRange();
    range.selectNodeContents(document.querySelector('h1'));
    const narrow = width < 960;
    const y = 1 - (narrow ? h1.top - box.top : h1.bottom - box.top - h1.height * 0.25) / tall;
    const nav = document.querySelector('nav').lastElementChild.getBoundingClientRect().right;
    gl.uniform2f(uClear, Math.max(range.getBoundingClientRect().right / tall + 0.26,
      nav / tall + (0.95 - y) * 0.62 + 0.02), y);
    gl.uniform1f(uNarrow, narrow ? 1 : 0);
    draw();
  }
  canvas.setAttribute('aria-hidden', 'true');
  host.append(canvas);
  size();
  document.fonts.ready.then(size);
  new ResizeObserver(size).observe(host);
  addEventListener('scroll', () => { if (scrollY < host.offsetHeight) queue(); }, { passive: true });
})();
