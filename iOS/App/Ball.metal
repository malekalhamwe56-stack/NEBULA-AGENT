// Screen Control. The glass ball from Nebula, with one of six drawings inside it.
// `energy` (0...1) follows the voice. Every drawing is a few sums for each point, with no layered noise,
// so the ball stays light on the phone during a long call.
#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

namespace ball {
constant float3 INK = float3(.055f,.075f,.095f);
constant float3 SLATE = float3(.56f,.71f,.76f);
constant float3 DEEP = float3(.20f,.33f,.40f);
constant float3 COPPER = float3(.89f,.60f,.42f);
constant float3 SAND = float3(.97f,.87f,.74f);
inline float bell(float d,float w){return exp(-d*d/(w*w));}
// Bright spots keep their colour instead of burning out to white.
inline float3 soft(float3 c){float m=max(c.r,max(c.g,c.b)); return m>.7f?c*((.7f+.3f*(1.f-exp(-(m-.7f)*1.6f)))/m):c;}
// 1 silk ribbons
inline float3 ribbons(float2 q,float depth,float time,float energy){
  float3 c=float3(0.f); float fall=sqrt(max(0.f,1.f-q.x*q.x));
  for(int i=0;i<5;i++){float f=float(i);
    float swing=.20f+.42f*energy;
    float y=fall*(swing*sin(q.x*(2.1f+f*.28f)+time*(.55f+f*.07f)+f*1.25f)+.16f*sin(q.x*4.3f-time*.5f+f*2.1f));
    float d=q.y-y; float w=.018f+.012f*f;
    float3 tint=mix(COPPER,SLATE,f/4.f);
    c+=tint*(bell(d,w)*.62f+bell(d,w*5.f)*.12f+(d>0.f?exp(-d*4.5f)*.10f:0.f))*(.35f+.65f*fall);
  } return c;}
// 2 sound bars standing in the glass
inline float3 bars(float2 q,float depth,float time,float energy){
  float n=9.f; float x=q.x*1.16f*n*.5f+n*.5f; float i=floor(x);
  if(i<0.f||i>=n) return float3(0.f);
  float u=(i+.5f)/n*2.f-1.f; float env=pow(1.f-u*u,.8f);
  float tall=env*(.20f+.16f*sin(time*2.2f+i*1.7f)+.22f*sin(i*2.4f+.6f)*.5f+.12f+energy*.42f);
  float2 b=float2((fract(x)-.5f)*2.f/n,q.y); float r=.052f; float2 d=abs(b)-float2(0.f,max(tall,.01f)); float s=length(max(d,float2(0.f)))-r;
  float3 tint=mix(COPPER,SLATE,(i+.5f)/n); float shade=.70f+.25f*clamp(-b.y/(tall+r)*.5f+.5f,0.f,1.f);
  return tint*shade*(1.f-smoothstep(-.006f,.008f,s))+tint*exp(-max(s,0.f)*20.f)*.16f*(1.f-smoothstep(.0f,.10f,s));}
// 3 liquid that rises with the voice
inline float4 liquid(float2 q,float depth,float time,float energy){
  float h=.10f-.30f*energy; float amp=.05f+.10f*energy;
  float back=h-.05f+amp*sin(q.x*3.1f-time*1.1f+2.f); float front=h+.03f+amp*sin(q.x*2.6f+time*1.4f);
  float3 c=float3(0.f); float a=0.f;
  float b=smoothstep(-.006f,.006f,q.y-back); c=mix(c,mix(DEEP*1.25f,SLATE*.75f,exp(-(q.y-back)*3.f)),b);
  float f=smoothstep(-.006f,.006f,q.y-front); c=mix(c,mix(COPPER*.62f,COPPER*1.02f,exp(-(q.y-front)*2.2f)),f);
  c+=SAND*bell(q.y-front,.012f)*.8f+SLATE*bell(q.y-back,.010f)*.5f*(1.f-f);
  return float4(c,max(b,f));}
// 4 a turning ball of points
inline float3 points(float2 q,float depth,float time,float energy){
  float3 c=float3(0.f);
  for(int side=0;side<2;side++){float z=side==0?depth:-depth;
    float ti=.42f; float3 p=float3(q.x,q.y*cos(ti)-z*sin(ti),q.y*sin(ti)+z*cos(ti));
    float lat=asin(clamp(p.y,-1.f,1.f)); float rows=17.f; float la=lat/3.14159f*rows; float row=floor(la)+.5f; float rl=row/rows*3.14159f;
    float cols=max(1.f,floor(cos(rl)*34.f+.5f)); float lon=(atan2(p.x,p.z)+time*.25f)/6.28318f*cols;
    float cl=(floor(lon)+.5f); float2 e=float2((lon-cl)/cols*6.28318f*cos(rl),(la-row)/rows*3.14159f);
    float wave=.5f+.5f*sin(rl*5.f+time*1.8f+sin(cl/cols*6.28318f*2.f+time)*1.4f);
    float r=(.018f+.030f*wave*(.55f+energy*.6f)); float facing=max(depth,.12f);
    float s=length(e)-r; float dotf=1.f-smoothstep(-.008f/facing,.008f/facing,s);
    float3 tint=mix(SLATE,COPPER,wave); c+=tint*dotf*(side==0?(.5f+.6f*wave):.16f);
  } return c;}
// 5 a spiral galaxy, seen at a slant
inline float3 galaxy(float2 q,float depth,float time,float energy){
  float a0=-.42f; float2 r2=float2(q.x*cos(a0)-q.y*sin(a0),q.x*sin(a0)+q.y*cos(a0)); float2 g=float2(r2.x,r2.y*2.0f)*1.12f;
  float r=length(g); float a=atan2(g.y,g.x); float arm=.5f+.5f*cos(2.f*(a+3.1f*log(r+.08f)-time*.35f));
  arm=pow(arm,2.4f); float disk=exp(-r*2.1f)*(1.f-smoothstep(.75f,1.05f,r));
  float3 c=mix(SLATE,COPPER,exp(-r*2.4f))*arm*disk*2.6f; c+=SLATE*.20f*disk;
  c+=SAND*exp(-r*r*(60.f-24.f*energy))*.8f+COPPER*exp(-r*4.f)*.55f;
  float2 k=floor(g*30.f); float st=fract(sin(dot(k,float2(12.9898f,78.233f)))*43758.5453f); float2 kf=fract(g*30.f)-.5f;
  c+=SAND*step(.90f,st)*(1.f-smoothstep(.05f,.24f,length(kf)))*(.25f+arm)*(1.f-smoothstep(.7f,1.f,r))*.9f; return c;}
// 6 rings of light around a core
inline float3 rings(float2 q,float depth,float time,float energy){
  float3 c=SAND*exp(-dot(q,q)*(70.f-30.f*energy))*.75f+COPPER*exp(-length(q)*5.f)*.55f;
  for(int i=0;i<4;i++){float f=float(i); float a=f*.785f+time*.16f; float2 p=float2(q.x*cos(a)-q.y*sin(a),q.x*sin(a)+q.y*cos(a));
    float A=.74f, B=.24f+.07f*sin(time*.7f+f*1.6f)+energy*.14f; float k=length(p/float2(A,B)); float2 gr=p/(float2(A,B)*float2(A,B)); float d=(k-1.f)*k/max(length(gr),.001f);
    float front=.55f+.45f*smoothstep(-.25f,.25f,p.y); float3 tint=mix(COPPER,SLATE,f/3.f);
    c+=tint*(bell(d,.016f)*.80f+bell(d,.07f)*.16f)*front;} return c;}
}

[[ stitchable ]] half4 screenBall(float2 position, half4 color, float2 size, float time, float energy, float shape) {
  int kind=int(shape+.5f);
  float2 p=position/size*2.f-1.f; float radius=length(p);
  if(radius>1.f) return half4(0);
  float limit=.80f+energy*.07f*(.85f+.15f*sin(time*5.f+atan2(p.y,p.x)*3.f));
  float inside=clamp(radius/limit,0.f,1.f), depth=sqrt(max(0.f,1.f-inside*inside)); float2 q=p/(.80f+energy*.06f); // steady, so that straight lines stay straight
  float3 body=mix(ball::INK*1.05f,ball::DEEP*.62f,(1.f-smoothstep(-.9f,1.f,q.y))*.6f+.2f*depth);
  float light=clamp(dot(normalize(float3(q,depth+.001f)),normalize(float3(-.45f,-.6f,.7f))),0.f,1.f);
  body*=.55f+.75f*light;
  float veil=smoothstep(0.f,.42f,depth);
  if(kind==1) body+=ball::ribbons(q,depth,time,energy)*veil;
  else if(kind==2) body+=ball::bars(q,depth,time,energy)*veil;
  else if(kind==3){float4 l=ball::liquid(q,depth,time,energy); body=mix(body,l.rgb*(.62f+.55f*light),l.a);}
  else if(kind==4) body+=ball::points(q,depth,time,energy)*smoothstep(0.f,.25f,depth);
  else if(kind==5) body+=ball::galaxy(q,depth,time,energy)*veil;
  else body+=ball::rings(q,depth,time,energy)*veil;
  body=ball::soft(body);
  float rim=pow(inside,7.f)*(.35f+energy*.5f); body+=rim*mix(ball::DEEP,ball::COPPER*.9f,.35f);
  // glass: a soft highlight at the upper left, a faint one below
  float2 h=q-float2(-.40f,-.56f); float ca=.80f,sa=-.60f; h=float2(h.x*ca-h.y*sa,h.x*sa+h.y*ca); body+=float3(1.f,.97f,.92f)*exp(-(h.x*h.x*9.f+h.y*h.y*34.f))*.17f;
  body+=ball::SLATE*pow(inside,14.f)*clamp(dot(q,float2(.5f,.8f)),0.f,1.f)*.30f;
  float edge=1.f-smoothstep(limit-.015f,limit,radius); float glow=(1.f-smoothstep(limit,1.f,radius))*(.10f+energy*.22f)*(1.f-edge);
  float3 rgb=body*edge+float3(.80f,.47f,.28f)*glow;
  return half4(half3(rgb),half(edge+glow));
}
