// A perspective ray for each pixel intersects four bevelled glass plates.
// The light between plates is integrated along the same ray, back to front.
const vertex = `
attribute vec2 position;
varying vec2 uv;
void main() {
  uv = position;
  gl_Position = vec4(position,0.,1.);
}`;

const fragment = `
precision highp float;
varying vec2 uv;
uniform sampler2D scene;
uniform float time;
uniform vec2 tilt;

float hash(vec2 p) {
  vec3 a = fract(p.xyx * vec3(.1031,.1030,.0973));
  a += dot(a,a.yzx + 33.33);
  return fract((a.x+a.y)*a.z);
}
mat2 rotate(float a) {
  return mat2(cos(a),sin(a),-sin(a),cos(a));
}
float box(vec2 p,vec2 halfSize,float radius) {
  vec2 q=abs(p)-halfSize+radius;
  return length(max(q,0.))+min(max(q.x,q.y),0.)-radius;
}
float glow(float d,float width) {
  return width/(abs(d)+width);
}
const vec3 gold=vec3(1.,.53,.21);
const vec3 rose=vec3(1.,.24,.41);
const vec3 pearl=vec3(.88,.77,1.);

vec3 beam(vec3 p) {
  float spread=clamp((p.z+5.8)*.172,0.,1.);
  vec2 q=p.xy-vec2(.68+p.z*.87,.03);
  float h=.09+spread*.94;
  float r=length(q/vec2(h*1.73,h));
  float band=q.y/h;
  float pulse=.86+.14*cos(p.z*4.-time*1.6);
  float shafts=pow(.5+.5*cos(band*24.),12.);
  return mix(gold,rose,min(1.,abs(band)*.65))*pulse*
    (exp(-2.*r*r)*(.33+shafts*.38)+exp(-18.*r*r)*.6);
}

void main(){
  vec2 xy=uv*vec2(3.55,2.45);
  xy.y-=.042*sin(time*.55);
  xy=rotate(-.135-tilt.y*.025)*xy;
  vec3 eye=vec3(tilt*.35,5.);
  vec3 ray=vec3(xy-eye.xy,-5.);
  vec3 col=vec3(.047,.043,.086);
  col+=vec3(.17,.067,.15)*exp(-.4*dot(xy,xy));
  col+=rose*.17*exp(-pow(length(xy-vec2(-1.,-.6)),2.));

  // Narrow travelling filaments fan out from the left into the volume.
  float s=clamp((xy.x+3.55)*.27,0.,1.);
  for(int i=0;i<18;i++){
    float n=hash(vec2(float(i),7.));
    float y=(n-.5)*(.23+1.76*s);
    float d=abs(xy.y-y);
    float streak=.5+.5*cos(s*5.-time*.85+n*46.);
    col+=mix(rose,gold,n)*s*(1.-smoothstep(.38,.8,s))*(.18+pow(streak,5.))*
      (exp(-d*230.)+glow(d,.007)*.68);
  }
  for(int i=0;i<3;i++){
    float layer=float(i)+1.;
    vec2 p=xy*(4.+layer)+vec2(-time*.24,time*.09)*layer+tilt*layer;
    float n=hash(floor(p));
    float d=length(fract(p)-vec2(.18+.64*n,.5+.31*sin(n*67.)));
    col+=mix(pearl,gold,n)*smoothstep(.84,1.,n)*exp(-d*24.)*
      (.54+.3*sin(time+n*50.));
  }

  float angle=.62+.04*sin(time*.29)+tilt.x*.095;
  mat2 local=rotate(-angle);
  vec3 dir=ray;
  dir.xz=local*ray.xz;
  float last=2.25;
  for(int i=3;i>=0;i--){
    float index=float(i);
    vec3 center=vec3(.68-index*.97,.03,-index*1.08);
    vec3 origin=eye-center;
    origin.xz=local*origin.xz;
    float t=-origin.z/dir.z;
    float stepSize=(last-t)/5.;
    for(int j=0;j<5;j++){
      col+=beam(eye+ray*(t+(float(j)+.5)*stepSize))*stepSize*4.2;
    }
    last=t;
    vec2 p=origin.xy+dir.xy*t;
    vec2 size=vec2(1.86,1.046);
    float d=box(p,size,.095);
    float outer=d-.072;
    float back=box(p-dir.xy/dir.z*.078,size,.095)-.072;
    float edge=min(outer,back);
    float spec=.5+.5*sin(4.*p.y+2.2*p.x+index+tilt.y);
    vec3 tint=mix(pearl,vec3(1.,.56,.4),1.-smoothstep(-.9,.8,p.y));
    col+=tint*(glow(edge,.024)*.29+glow(edge,.12)*.085);
    if(edge<.009){
      vec2 st=.5+p/(size*2.);
      st.y=1.-st.y;
      // Displace reflected scenery across the rounded edge.
      vec2 bent=st+.04*sin(outer*36.)*normalize(p+.0001)*exp(-abs(outer)*18.);
      vec3 reflected=texture2D(scene,clamp(bent,.001,.999)).rgb;
      vec3 glass=col*.68+reflected*.21+pearl*(.04+.1*spec);
      glass+=pearl*.14*pow(max(0.,cos(p.x*1.9+p.y+index)),8.);
      vec3 rim=tint*(.22+.32*spec)+reflected*.34;
      rim+=tint*(.43*glow(outer,.009)+.62*glow(edge,.006)+.55*glow(d,.007));
      rim+=pearl*.34*pow(spec,12.);
      if(i==0){
        glass=texture2D(scene,clamp(st,.001,.999)).rgb;
        glass+=pearl*(.08*pow(max(0.,cos(p.x*1.8+p.y+tilt.x)),8.)+.14*glow(d,.01));
      }
      vec3 plate=mix(glass,rim,smoothstep(-.009,.002,d));
      col=mix(col,plate,1.-smoothstep(-.006,.006,edge));
    }
    float flare=length((p+vec2(1.93,.04))*vec2(.42,1.));
    col+=gold*(.55*exp(-flare*8.)+.57*exp(-flare*38.));
  }
  col+=(hash(gl_FragCoord.xy)-.5)*.013;
  gl_FragColor=vec4(col,1.);
}`;

const canvas = document.querySelector('canvas');
const motion = matchMedia('(prefers-reduced-motion: reduce)');
let started = false;

function start() {
  if (started || motion.matches) return;
  started = true;
  const gl = canvas.getContext('webgl', {alpha:false, antialias:false, depth:false});
  if (!gl) return;
  const program = gl.createProgram();
  for (const [type, source] of [[gl.VERTEX_SHADER,vertex],[gl.FRAGMENT_SHADER,fragment]]) {
    const shader = gl.createShader(type);
    gl.shaderSource(shader, source);
    gl.compileShader(shader);
    gl.attachShader(program,shader);
  }
  gl.linkProgram(program);
  if (!gl.getProgramParameter(program,gl.LINK_STATUS)) return;
  gl.useProgram(program);
  gl.bindBuffer(gl.ARRAY_BUFFER,gl.createBuffer());
  gl.bufferData(gl.ARRAY_BUFFER,new Float32Array([-1,-1,3,-1,-1,3]),gl.STATIC_DRAW);
  const position = gl.getAttribLocation(program,'position');
  gl.enableVertexAttribArray(position);
  gl.vertexAttribPointer(position,2,gl.FLOAT,false,0,0);
  const clock = gl.getUniformLocation(program,'time');
  const tilt = gl.getUniformLocation(program,'tilt');
  let visible=false, ready=false, frame, previous=0, time=0, x=0, y=0, dx=0, dy=0;
  function draw(now) {
    frame=requestAnimationFrame(draw);
    if (now-previous < 32) return;
    time+=Math.min(50,now-previous)/1000;
    previous=now;
    x+=(dx-x)*.075;
    y+=(dy-y)*.075;
    paint();
    canvas.classList.add('live');
  }
  function paint() {
    gl.uniform1f(clock,time);
    gl.uniform2f(tilt,x,y);
    gl.drawArrays(gl.TRIANGLES,0,3);
  }
  function sync() {
    cancelAnimationFrame(frame);
    if (ready && visible && !document.hidden && !motion.matches) frame=requestAnimationFrame(draw);
    if (!ready || motion.matches) canvas.classList.remove('live');
  }
  new ResizeObserver(() => {
    const w=Math.min(1240,Math.round(canvas.clientWidth*Math.min(devicePixelRatio,1.75)));
    if (w===canvas.width) return;
    canvas.width=w;
    canvas.height=Math.round(w*49/71);
    gl.viewport(0,0,w,canvas.height);
    if (ready) paint(); // resizing clears the canvas to black
  }).observe(canvas);
  new IntersectionObserver(([entry]) => { visible=entry.isIntersecting; sync(); }).observe(canvas);
  document.addEventListener('visibilitychange',sync);
  motion.addEventListener('change',sync);
  canvas.addEventListener('webglcontextlost',()=>{ready=false;sync();});
  window.addEventListener('pointermove',e=>{
    dx=e.clientX/innerWidth*2-1;
    dy=e.clientY/innerHeight*2-1;
  });
  const picture=new Image();
  picture.onload=()=>{
    gl.bindTexture(gl.TEXTURE_2D,gl.createTexture());
    gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MIN_FILTER,gl.LINEAR);
    for(const axis of [gl.TEXTURE_WRAP_S,gl.TEXTURE_WRAP_T]) gl.texParameteri(gl.TEXTURE_2D,axis,gl.CLAMP_TO_EDGE);
    gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,gl.RGBA,gl.UNSIGNED_BYTE,picture);
    ready=gl.getError()===gl.NO_ERROR;
    sync();
  };
  picture.src='img/scene.png';
}
motion.addEventListener('change',start);
start();
