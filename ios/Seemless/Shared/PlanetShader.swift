import simd
import SeemlessCore

/// The planets of `MixCoverArt` once more, for the graphics chip, so that a mix's planet goes round live. Both draw the same picture:
/// whoever changes one changes the other, and raises the number of the `MixWorlds` folder.
enum PlanetShader {
    /// As `PlanetLook` in the shader.
    struct Look {
        var sky0, sky1, lit, shade, sign, more: SIMD4<Float>
        init(_ l: MixCoverArt.Look) {
            func c(_ n: Int) -> SIMD4<Float> { let v = l.colours[n]; return SIMD4<Float>(v.x, v.y, v.z, 1) }
            sky0 = c(0); sky1 = c(1); lit = c(2); shade = c(3); sign = c(4)
            more = SIMD4<Float>(Float(l.sign), l.tilt, 0, 900)
        }
    }

    static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Corner { float4 at [[position]]; float2 uv; };
    vertex Corner planet_vertex(uint i [[vertex_id]]) {
        float2 p = float2((i << 1) & 2, i & 2);
        Corner c; c.at = float4(p * float2(2, -2) + float2(-1, 1), 0, 1); c.uv = p; return c;
    }
    struct PlanetLook { float4 k0, k1, a, b, c, m; };   // m: sign, tilt, time from 0 to 1, side in pixels
    struct PlanetPen {
        float S, TL, T, N, E, a;
        float3 K0, K1, A, B, C;
        float cv(float d) {
            return clamp(.5-d/E,0.,1.);
        }
        float dm(float2 p) {
            return smoothstep(.05,1.5,length(p+float2(.42,.46)));
        }
        float dc(float2 p,float2 c,float r) {
            return length(p-c)-r;
        }
        bool is(float k) {
            return abs(S-k)<.5;
        }
        float heart(float2 p) {
            float x=abs(p.x),y=.55-p.y;
            if(x+y>1.)return length(float2(x-.25,y-.75))-.35355;
            float m=.5*max(x+y,0.);
            float n=min(length(float2(x,y-1.)),length(float2(x-m,y-m)));
            return x<y?-n:n;
        }
        float3 hoop(float3 c,float2 u,float dk,float at,float w,float fl,bool fr,float al) {
            if((u.y>=0.)!=fr)return c;
            float k=length(float2(u.x,u.y/fl));
            float ac=fl+(1.-fl)*abs(u.x)/max(k,.001);
            float th=fl+(1.-fl)*min(abs(u.x)/at,1.);
            float l=is(0.)?.5+.5*cos(atan2(u.y/fl,u.x)-a-2.4):0.;
            float3 t=mix(mix(C,B,.25+.3*dk),float3(1),.55*l*l*l);
            return mix(c,t,cv(abs((k-at)*ac)-w*th)*al);
        }
        float3 hoops(float3 c,float2 u,float dk,bool f) {
            if(is(0.))return hoop(c,u,dk,1.62,.17,.27+.06*sin(a),f,1.);
            if(!is(11.))return c;
            c=hoop(c,u,dk,1.38,.016,.3,f,.9);
            return hoop(c,u,dk,1.72,.016,.3,f,.7);
        }
        float3 ball(float3 c,float2 q,float2 m,float r,float sh) {
            return mix(c,mix(C,mix(C,B,sh),dm((q-m)/r)),cv(dc(q,m,r)));
        }
        float3 sat(float3 c,float2 q,float2 u,bool f) {
            if(is(0.)&&(sin(.75+a)>=0.)==f) {
                float2 m=1.62*float2(cos(.75+a),(.27+.06*sin(a))*sin(.75+a));
                c=mix(c,mix(mix(C,float3(1),.7),B,.35*dm((u-m)/.17)),cv(dc(u,m,.17)));
            }
            if(is(11.)) {
                float o=.56+2.*a,t=3.69+a;
                if((sin(o)>=0.)==f)c=mix(c,C,cv(dc(u,float2(1.38*cos(o),.414*sin(o)),.1)));
                if((sin(t)>=0.)==f)c=mix(c,C,cv(dc(u,float2(1.72*cos(t),.516*sin(t)),.07)));
            }
            if(is(2.)&&(sin(a)>=0.)==f) {
                float l=1.28*cos(a),o=.42*sin(a);
                c=ball(c,q,float2(.741*l+.672*o,.741*o-.672*l),.25,.55);
            }
            if(is(9.)&&(sin(2.2+a)>=0.)==f) {
                float l=1.5*cos(2.2+a),o=.5*sin(2.2+a);
                c=ball(c,q,float2(.94*l+.34*o,.94*o-.34*l),.46,.5);
            }
            return c;
        }
        float hole(float3 g,float2 h,float r) {
            float z=sqrt(1.-dot(h,h));
            return .75*cv(min(length(g-float3(h,z)),length(g+float3(h,z)))-r);
        }
        float3 body(float2 q,float2 u,float r,float dk) {
            float3 o=mix(A,B,dk);
            float ca=cos(a),sa=sin(a),z=sqrt(max(1.-dot(q,q),0.));
            float3 g=float3(q.x*ca-z*sa,q.y,q.x*sa+z*ca);
            if(is(1.)) {
                float3 t=mix(C,B,.25);
                float b=.1*(1.-u.x*u.x)+.07*sin(u.x*3.-a)+u.y;
                o=mix(o,t,.85*cv(abs(b+.42)-.11));
                o=mix(o,t,.85*cv(abs(b-.02)-.17));
                o=mix(o,t,.85*cv(abs(b-.5)-.09));
            }
            else if(is(3.)) {
                for(int k=0;k<3;k++) {
                    float n=float(k);
                    o=mix(o,mix(B,C,.35+.32*n),cv(.37*n-.12+.08*sin(q.x*4.6+n*2.1+(k==1?2.:1.)*a)-q.y));
                }
            }
            else if(is(4.)) {
                o=mix(o,C,cv(u.y+.52+.16*u.x*u.x-.09*sin(u.x*6.+a)));
                o=mix(o,C,cv(.8+.1*u.x*u.x-u.y));
            }
            else if(is(5.))o=mix(B,mix(A,C,dk),cv(-dc(q,float2(.36*ca-.2*sa,.36*sa+.2*ca),.94)));
            else if(is(6.)) {
                o=mix(o,mix(A,C,.34),cv(r-.74-.05*sin(2.*a)));
                o=mix(o,mix(A,C,.68),cv(r-.5-.05*sin(2.*a+.9)));
                o=mix(o,C,cv(r-.27-.05*sin(2.*a+1.8)));
            }
            else if(is(7.)) {
                float3 t=mix(B,K0,.28);
                o=mix(o,t,hole(g,float2(-.3,-.28),.24));
                o=mix(o,t,hole(g,float2(.34,.1),.17));
                o=mix(o,t,hole(g,float2(-.12,.46),.13));
                o=mix(o,t,hole(g,float2(.22,-.54),.09));
            }
            else if(is(8.))o=mix(o,mix(C,K0,.3*dk),cv(.1+.11*sin(u.x*3.4+a)-u.y));
            else if(is(10.)) {
                float s=.5+.5*sin(atan2(q.y,q.x)*2.+r*5.2-2.*a),f=.5*min(E*3./max(r,.05),.5);
                o=mix(o,C,.62*smoothstep(.5-f,.5+f,s));
            }
            else if(is(12.)) {
                float x=g.z>=0.?g.x:-g.x;
                o=mix(o,C,.95*cv(heart(float2(x,q.y-.04)/1.05)*1.05));
            }
            else if(is(13.))o=mix(B,K0,.35);
            else if(is(14.)) {
                float w=abs(cos(2.5*(atan2(q.y,q.x)-.3-.4*a)));
                o=mix(o,C,cv(r-.62*(.55+.45*pow(w,.8))));
                o=mix(o,mix(A,float3(1,.85,.35),.8),cv(r-.15));
            }
            else if(is(15.)) {
                float2 l=-.62*float2(ca-sa,sa+ca);
                o=mix(o,C,.3*cv(dc(q,l,1.405)));
                o=mix(o,C,.42*cv(dc(q,l,.97)));
                o=mix(o,C,.54*cv(dc(q,l,.564)));
            }
            return o;
        }
        float3 star(float3 c,float2 p,float3 s) {
            return mix(c,float3(1),.75*s.z*clamp((.0042*s.z-length(p-s.xy))*N+.5,0.,1.));
        }
        float3 at(float2 p) {
            a=6.28318530718*T;
            float R=.265*(is(0.)||is(11.)?.78:1.);
            E=1./N/R;
            float3 c=mix(K0,K1,smoothstep(-.1,1.25,.35*p.x+.8*p.y));
            c=star(c,p,float3(.1,.3,1));
            c=star(c,p,float3(.88,.22,.8));
            c=star(c,p,float3(.2,.66,.7));
            c=star(c,p,float3(.84,.62,1));
            c=star(c,p,float3(.13,.12,.6));
            float2 q=(p-float2(.5+.018*(cos(a)-1.),.43+.018*sin(a)))/R;
            float r=length(q),t=TL+(is(0.)?.12*sin(a):0.);
            float2 u=float2(q.x*cos(t)-q.y*sin(t),q.x*sin(t)+q.y*cos(t));
            c=mix(c,A,(is(5.)?.11:.22)*exp(-max(r-1.,0.)/.34));
            float on=cv(r-1.),dk=dm(q);
            c=hoops(c,u,dk,false);
            c=sat(c,q,u,false);
            if(on>0.)c=mix(c,body(q,u,r,dk),on);
            c=hoops(c,u,dk,true);
            c=sat(c,q,u,true);
            if(is(13.)) {
                float k=max(r-1.,0.);
                float2 g=float2(.6*cos(a)+.8*sin(a),.6*sin(a)-.8*cos(a));
                c=mix(c,C,clamp((1.-on)*(.95*exp(-k/.035)+.4*exp(-k/.22))*(.625+.375*dot(q,g)/max(r,.001)),0.,1.));
            }
            return c;
        }
    };
    fragment float4 planet_fragment(Corner in [[stage_in]], constant PlanetLook &l [[buffer(0)]]) {
        PlanetPen pen;
        pen.S = l.m.x; pen.TL = l.m.y; pen.T = l.m.z; pen.N = l.m.w; pen.E = 0; pen.a = 0;
        pen.K0 = l.k0.xyz; pen.K1 = l.k1.xyz; pen.A = l.a.xyz; pen.B = l.b.xyz; pen.C = l.c.xyz;
        return float4(pen.at(in.uv), 1);
    }
    """
}
