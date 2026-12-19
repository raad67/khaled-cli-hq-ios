#include "../Core/HQ.hpp"
#include <iostream>
#include <cassert>
#include <cmath>
#include <cstring>
int main(int argc,char** argv){
    try {
        if(argc==1){
            using namespace hq;
            for(auto rate:{23.976023976,24.,25.,29.97002997,30.,48.,50.,59.94005994,60.,100.,119.88011988,120.,240.}){
                std::vector<double> pts;
                for(int n=0;n<240;n++) pts.push_back(n/rate);
                auto p=plan(pts,240/rate);
                int k=rate>120?2:1;
                assert(p.step==k&&p.source.size()==size_t(240/k)&&std::abs(p.fps()-rate/k)<1e-6);
                for(int i=0;i<240/k;++i)assert(p.source[i]==unsigned(i*k));
            }
            for (int seconds : {1,60}) {
                std::vector<double> times;
                for(int i=0;i<seconds*60;i++) if(i%7!=2)times.push_back(i/60.);
                auto q=plan(times,seconds);
                assert(q.variable && q.fps()==60 && q.source.size()==size_t(60*seconds));
                assert(q.source.front()==0 && q.source.back()==times.size()-1);
                for (auto index:q.source)assert(index<times.size());
            }
            auto p=plan({0,0.1,0.2,0.3,0.5,0.6},0.7);
            assert(p.variable&&p.source.size()==7&&p.source[4]==3);
            assert(fit(3840,2160,1080).width==1920 && fit(2160,3840,1440).height==2560);
            assert(fit(720,1280,2160).height==1280 && fit(1179,2556,1440).width==1178);
            assert(bitRate(2160,120)==180000000 && bitRate(1080,59.94)==18000000);
            assert(std::isinf(psnr((const uint8_t*)"abc",(const uint8_t*)"abc",3)));
            std::cout<<"Timing, frame selection, dimensions and rates passed\n";return 0;
        }
        assert(argc==4);
        if(!strcmp(argv[1],"measure")){
            std::vector<double> pts;
            double pts_time;
            while(std::cin>>pts_time) pts.push_back(pts_time);
            auto p=hq::plan(pts,std::stod(argv[2]));
            assert(p.source.size()==size_t(std::stoul(argv[3])));
            assert(!pts.empty() && p.source.back()<pts.size());
            std::cout<<pts.size()<<" "<<p.source.size()<<" "<<p.fps()<<" "<<p.variable<<"\n";
            return 0;
        }
        hq::Stats s;
        if(!strcmp(argv[1],"check"))s=hq::verify(argv[2],argv[3]);
        else if(!strcmp(argv[1],"cancel"))s=hq::transform(argv[2],argv[3],[](double p){return p<0.5;});
        else s=hq::transform(argv[2],argv[3]);
        std::cout<<s.frames<<" "<<s.declared<<" "<<s.audioSamples<<" "<<s.bytes<<"\n";
    }catch(const std::exception& e){std::cerr<<e.what()<<"\n";return 1;}
}
