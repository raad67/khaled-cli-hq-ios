#include "HQ.hpp"
#include <algorithm>
#include <cmath>
#include <numeric>
#include <stdexcept>

namespace hq {
struct Rate {
    int n,d;
    double value() const { return double(n)/d; }
    void reduce(){int g=std::gcd(n,d); n/=g; d/=g;}
};
static Rate closest(double f) {
    const Rate rates[]={{24000,1001},{24,1},{25,1},{30000,1001},{30,1},{48,1},{50,1},{60000,1001},{60,1}};
    return *std::min_element(std::begin(rates),std::end(rates),[=](Rate a,Rate b){
        return std::abs(a.value()-f)<std::abs(b.value()-f);
    });
}
static Rate snap(double f) {
    Rate a{int(std::round(f)),1}, b{int(std::round(f*1.001))*1000,1001};
    Rate r=std::abs(a.value()-f)<=std::abs(b.value()-f)?a:b;
    if(std::abs(r.value()-f)<0.0005*f) return r;
    r=closest(f);
    return std::abs(r.value()-f)<0.005*f?r:Rate{0,1};
}
Plan plan(std::vector<double> pts, double duration) {
    if(pts.empty()||pts.size()>MaxFrames||!std::isfinite(duration)||duration<=0)
        throw std::runtime_error("Invalid video length");
    for(double t:pts) if(!std::isfinite(t)) throw std::runtime_error("Invalid sample timestamp");
    std::sort(pts.begin(),pts.end());
    std::vector<double> gaps;
    for(size_t i=1;i<pts.size();i++) if(pts[i]>pts[i-1]) gaps.push_back(pts[i]-pts[i-1]);
    if(gaps.empty()&&pts.size()>1) throw std::runtime_error("No distinct presentation times");
    if(gaps.empty()) gaps.push_back(1.0/30);
    std::sort(gaps.begin(),gaps.end());
    double med=0.5*(gaps[(gaps.size()-1)/2]+gaps[gaps.size()/2]);
    double hz=1/med;
    if(hz<0.01||hz>10000) throw std::runtime_error("Invalid frame rate");
    auto irregular=std::count_if(gaps.begin(),gaps.end(),[=](double g){return std::abs(g-med)>med*0.25;});
    Plan p;
    p.variable=irregular>gaps.size()*0.05;
    Rate src=snap(hz);
    if(!src.n){
        src={int(std::round(hz)),1};
        for(int d=2;d<=1001;d++){
            Rate v{int(std::round(hz*d)),d};
            if(std::abs(v.value()-hz)<std::abs(src.value()-hz)) src=v;
        }
    }
    int k=1;
    while(src.value()/k>120.5) k++;
    Rate target{src.n,src.d*k};
    if(!snap(target.value()).n && target.value()<=120) target=closest(target.value());
    target.reduce();
    p.num=target.n; p.den=target.d;
    double ratio=src.value()/target.value();
    p.step=(p.variable||std::abs(ratio-std::round(ratio))>1e-7)?0:int(std::round(ratio));
    // Don't allow a long camera gap to cause an audio drift, even for a nominally CFR clip.
    double tol=std::max({0.05,2.0/p.fps(),duration*0.002});
    if(p.step>0 && std::abs(std::ceil(double(pts.size())/p.step)/p.fps()-duration)>tol){
        p.variable=true; p.step=0;
    }
    if(p.step){
        for(uint32_t i=0;i<pts.size();i+=p.step) p.source.push_back(i);
    }else{
        if(duration*p.fps()>MaxFrames) throw std::runtime_error("Too many samples");
        uint32_t n=std::max(1,int(std::round(duration*p.fps()))),i=0;
        for(uint32_t j=0;j<n;j++){
            double next=(j+0.5)/p.fps();
            while(i+1<pts.size()&&pts[i+1]-pts.front()<next-1e-9) ++i;
            p.source.push_back(i);
        }
    }
    return p;
}
Dimensions fit(double w,double h,int side){
    if(!std::isfinite(w)||!std::isfinite(h)||w<2||h<2||w>65536||h>65536||side<2)
        throw std::runtime_error("Invalid video dimensions");
    double scale=std::min(1.,side/std::min(w,h));
    auto even=[=](double x){return 2*std::max(1,int(std::min(std::floor(x/2),std::round(x*scale/2))));};
    return {even(w),even(h)};
}
int bitRate(int side,double fps){
    int mbps=side==2160?45:(side==1440?28:18);
    if(std::round(fps)>60) mbps=mbps*int(std::round(fps))/30;
    return mbps*1000000;
}
double psnr(const uint8_t* a,const uint8_t* b,size_t n){
    if(!n) throw std::runtime_error("Empty preview");
    uint64_t err=0;
    for(size_t i=0;i<n;++i){int d=int(a[i])-int(b[i]);err+=d*d;}
    return err?10*std::log10(65025.*n/err):INFINITY;
}
}
