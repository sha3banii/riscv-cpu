// Plays a register trace on NV_nvdla with a simple 64-bit memory: LAT cycles latency, one beat per cycle.
#include "VNV_nvdla.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <vector>
#include <cstring>
typedef unsigned long long u64; typedef unsigned u32;
static std::vector<unsigned char> M(1<<24); static const u32 MK=(1<<24)-1;
VNV_nvdla *t; u64 cyc=0; int LAT=20;
struct R{u64 at;u32 a;int id;bool last;}; std::deque<R> rq; struct W{u32 a;int id,len;}; std::deque<W> aw; std::deque<std::pair<u64,int>> bq; u64 rb=0,wb=0; int beat=0;
struct WD{u64 d;int s;bool l;}; std::deque<WD> wd;
u64 csb_rd; bool csb_got; 
void tick(){
  // inputs were set before; settle, sample, clock
  bool rv=!rq.empty()&&rq.front().at<=cyc; t->nvdla_core2dbb_r_rvalid=rv; if(rv){u64 v;memcpy(&v,&M[rq.front().a&MK&~7u],8);t->nvdla_core2dbb_r_rdata=v;t->nvdla_core2dbb_r_rid=rq.front().id;t->nvdla_core2dbb_r_rlast=rq.front().last;}
  bool bv=!bq.empty()&&bq.front().first<=cyc; t->nvdla_core2dbb_b_bvalid=bv; if(bv)t->nvdla_core2dbb_b_bid=bq.front().second;
  t->nvdla_core2dbb_ar_arready=1;t->nvdla_core2dbb_aw_awready=1;t->nvdla_core2dbb_w_wready=1;
  t->eval();
  bool rpop=rv&&t->nvdla_core2dbb_r_rready,bpop=bv&&t->nvdla_core2dbb_b_bready;
  if(t->nvdla_core2dbb_ar_arvalid){int n=t->nvdla_core2dbb_ar_arlen;for(int i=0;i<=n;i++)rq.push_back({cyc+LAT+i,(u32)t->nvdla_core2dbb_ar_araddr+8*i,t->nvdla_core2dbb_ar_arid,i==n});}
  if(t->nvdla_core2dbb_aw_awvalid)aw.push_back({(u32)t->nvdla_core2dbb_aw_awaddr,t->nvdla_core2dbb_aw_awid,t->nvdla_core2dbb_aw_awlen});
  if(t->nvdla_core2dbb_w_wvalid)wd.push_back({t->nvdla_core2dbb_w_wdata,t->nvdla_core2dbb_w_wstrb,(bool)t->nvdla_core2dbb_w_wlast});
  if(t->nvdla2csb_valid){csb_rd=t->nvdla2csb_data;csb_got=true;}
  if(rpop){rq.pop_front();rb++;} if(bpop)bq.pop_front();
  while(!aw.empty()&&!wd.empty()){W&w=aw.front();for(int i=0;i<8;i++)if(wd.front().s>>i&1)M[(w.a+8*beat+i)&MK]=wd.front().d>>(8*i);wb++;bool l=wd.front().l;wd.pop_front();beat++;if(l){bq.push_back({cyc+LAT,w.id});aw.pop_front();beat=0;}}
  t->dla_core_clk=1;t->dla_csb_clk=1;t->eval();t->dla_core_clk=0;t->dla_csb_clk=0;t->eval();cyc++;
}
u32 csb(bool w,u32 a,u32 d){t->csb2nvdla_valid=1;t->csb2nvdla_addr=a>>2;t->csb2nvdla_wdat=d;t->csb2nvdla_write=w;t->csb2nvdla_nposted=0;
  for(;;){t->eval();bool r=t->csb2nvdla_ready;csb_got=false;tick();if(r)break;} t->csb2nvdla_valid=0; if(!w){int n=0;while(!csb_got&&n++<1000)tick();return csb_rd;} return 0;}
int main(int c,char**v){Verilated::commandArgs(c,v);t=new VNV_nvdla;LAT=atoi(v[2]);
  t->dla_core_clk=t->dla_csb_clk=0;t->direct_reset_=1;t->dla_reset_rstn=0;t->test_mode=0;t->global_clk_ovr_on=0;t->tmc2slcg_disable_clock_gating=0;
  for(int i=0;i<40;i++)tick();t->dla_reset_rstn=1;for(int i=0;i<400;i++)tick();
  FILE*f=fopen(v[1],"r");char op;u32 a,b;char fn[512];u64 start=0;
  while(fscanf(f," %c",&op)==1){
    if(op=='F'){fscanf(f,"%x %511s",&a,fn);FILE*g=fopen(fn,"rb");int ch;while((ch=fgetc(g))!=EOF)M[a++&MK]=ch;fclose(g);}
    else if(op=='W'){fscanf(f,"%x %x",&a,&b);csb(1,a,b);}
    else if(op=='P'){fscanf(f,"%x %x",&a,&b);int n=0;while(csb(0,a,0)!=b)if(n++>60000){printf("poll %x stuck at %x\n",a,csb(0,a,0));return 1;}}
    else if(op=='S'){start=cyc;rb=wb=0;}
    else if(op=='I'){u64 g=cyc;while(!t->dla_intr){tick();if(cyc-g>4000000){printf("no interrupt\n");return 1;}}u64 e=cyc;
      printf("%llu cycles, %llu bytes read, %llu written\n",e-start,rb*8,wb*8);for(int i=0;i<200;i++)tick();u32 s=csb(0,0x100c,0);csb(1,0x100c,s);for(int i=0;i<100;i++)tick();printf("status %x\n",s);}
    else if(op=='D'){fscanf(f,"%x %x %511s",&a,&b,fn);FILE*g=fopen(fn,"wb");for(u32 i=0;i<b;i++)fputc(M[(a+i)&MK],g);fclose(g);}
  }
  return 0;}
