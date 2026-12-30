// Signal activity with real gate and wire delays, so with glitches.
//   glitch_sim <prep file> <vcd> <windows' length in cycles> <out prefix> [cell delay scale, %]
// The recording (no delays) gives every net's settled value at both clock edges of each cycle. Every
// cycle is replayed on its own: flip-flops and SRAMs take their recorded new value when the clock reaches them through
// the clock tree; everything else is simulated, with inertial delays (a pulse shorter than the gate's delay dies).
// Check: at the end of the cycle each net must have its recorded value.
// Writes <out>.saif (with glitches) and <out>_zero.saif (without).
#include <array>
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <mutex>
#include <queue>
#include <sstream>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>
using namespace std;
typedef unsigned long long u64;
struct In { int net, wr, wf, d[2][2]; };          // d[0: output edge = input edge, 1: opposite][0 rise, 1 fall]
struct Gate { char k; u64 t; int o; vector<In> in; };
struct Sink { int g, p; };
struct Var { vector<array<int, 3>> b; };
static vector<Gate> G; static vector<string> name; static vector<vector<Sink>> S; static vector<int> drv;
static unordered_map<string, Var> ids; static vector<pair<int, int>> alias_;
static vector<vector<char>> st;                   // settled values: 2 per cycle
static const int T = 10000;
struct Ev { int t; unsigned seq; int a, b; bool operator<(const Ev &o) const { return t != o.t ? t > o.t : seq > o.seq; } };  // b<0: output a, value ~b; else gate a, pin b>>1, value b&1
struct Sim {
    vector<char> v, lq; vector<unsigned> pin; vector<unsigned> pend; vector<char> pv; vector<u64> tc; unsigned seq = 0; u64 bad = 0; int last = 0; vector<u64> badn; u64 dead = 0;
    priority_queue<Ev> q;
    Sim() : v(name.size()), lq(G.size()), pin(G.size()), pend(G.size()), pv(G.size()), tc(name.size()), badn(name.size()) {}
    void net(int n, char x, int t) {
        if (v[n] == x) return; v[n] = x; tc[n]++; if (t > last) last = t;
        for (auto &s : S[n]) { auto &i = G[s.g].in[s.p]; q.push({t + (x ? i.wr : i.wf), ++seq, s.g, s.p << 1 | x}); }
    }
    void out(int g, char x, int t, int d) {
        int o = G[g].o;
        if (pend[g]) { if (pv[g] == x) return; pend[g] = 0; if (v[o] == x) { dead++; return; } }
        else if (v[o] == x) return;
        pend[g] = ++seq; pv[g] = x; q.push({t + d, seq, g, ~(int)x});
    }
    void run(int c) {
        auto &p = st[2 * c - 1], &h = st[2 * c], &l = st[2 * c + 1]; v = p; last = 0;
        for (size_t g = 0; g < G.size(); g++) {
            unsigned x = 0; for (size_t i = 0; i < G[g].in.size(); i++) x |= (unsigned)v[G[g].in[i].net] << i; pin[g] = x; pend[g] = 0;
        }
        for (size_t n = 0; n < v.size(); n++) if (drv[n] < 0) {
            if (h[n] != p[n]) q.push({0, ++seq, -1 - (int)n, h[n]}); if (l[n] != h[n]) q.push({T / 2, ++seq, -1 - (int)n, l[n]});
        }
        while (!q.empty()) {
            Ev e = q.top(); q.pop();
            if (e.a < 0) { net(-1 - e.a, e.b, e.t); continue; }
            Gate &g = G[e.a];
            if (e.b < 0) { if (pend[e.a] == e.seq) { pend[e.a] = 0; net(g.o, ~e.b, e.t); } continue; }
            int i = e.b >> 1, x = e.b & 1; if ((int)(pin[e.a] >> i & 1) == x) continue;
            pin[e.a] ^= 1u << i; In &in = g.in[i]; char y;
            switch (g.k) {
            case 'C': y = g.t >> pin[e.a] & 1; break;
            case 'F': if (!x) continue; y = h[g.o]; break;
            case 'L': if (!(pin[e.a] & 1)) continue; y = pin[e.a] >> 1 & 1; break;
            default: if (i) continue; y = x ? pin[e.a] >> 1 & 1 : 0;
            }
            out(e.a, y, e.t, in.d[y != x][!y]);
        }
        for (size_t n = 0; n < v.size(); n++) if (v[n] != l[n]) { bad++; badn[n]++; }
    }
};
int main(int c, char **a) {
    ifstream f(a[1]); size_t nn, ng, ni, na; f >> nn >> ng >> ni >> na; string s; getline(f, s);
    double sc = c > 5 ? atof(a[5]) / 100 : 1;
    name.resize(nn); for (auto &x : name) getline(f, x);
    alias_.resize(na); for (auto &x : alias_) f >> x.first >> x.second;
    G.resize(ng); S.resize(nn); drv.assign(nn, -1);
    for (size_t g = 0; g < ng; g++) {
        int n; f >> G[g].k >> G[g].t >> G[g].o >> n; G[g].in.resize(n); drv[G[g].o] = g;
        for (int p = 0; p < n; p++) { auto &i = G[g].in[p]; f >> i.net >> i.wr >> i.wf >> i.d[0][0] >> i.d[0][1] >> i.d[1][0] >> i.d[1][1]; S[i.net].push_back({(int)g, p});
            for (auto &r : i.d) for (auto &d : r) d = d * sc; }
    }
    for (size_t i = 0; i < ni; i++) { string id; int n; f >> id >> n; auto &v = ids[id].b; v.resize(n); for (auto &x : v) f >> x[0] >> x[1] >> x[2]; }
    for (auto &x : alias_) drv[x.first] = 1 << 30;   // an output port that repeats a net: copied below
    ifstream w(a[2]); vector<char> cur(nn, 0); bool body = false; bool first = true;
    while (getline(w, s)) {
        if (!body) { body = s.rfind("$enddefinitions", 0) == 0; continue; }
        if (s.empty()) continue;
        if (s[0] == '#') { if (!first) st.push_back(cur); first = false; continue; }
        string v, id; if (s[0] == 'b') { size_t k = s.find(' '); v = s.substr(1, k - 1); id = s.substr(k + 1); } else { v = s.substr(0, 1); id = s.substr(1); }
        auto it = ids.find(id); if (it == ids.end()) continue;
        for (auto &x : it->second.b) { int k = (int)v.size() - x[1] + x[0]; cur[x[2]] = k >= 0 && v[k] == '1'; }
    }
    st.push_back(cur);
    int N = st.size() / 2, wl = atoi(a[3]), used = 0; vector<int> cyc; for (int k = 1; k < N; k++) if (k % wl) cyc.push_back(k);
    used = cyc.size(); atomic<int> nx{0}; mutex m; Sim tot; int last = 0; vector<thread> th; int nth = getenv("JOBS") ? atoi(getenv("JOBS")) : 4;
    vector<int> hist(41);
    for (int j = 0; j < nth; j++) th.emplace_back([&] {
        Sim z; vector<int> h(41); int la = 0; for (int i; (i = nx++) < used;) { z.run(cyc[i]); la = max(la, z.last); h[min(z.last / 250, 40)]++; }
        lock_guard<mutex> k(m); for (size_t n = 0; n < nn; n++) tot.tc[n] += z.tc[n], tot.badn[n] += z.badn[n]; tot.bad += z.bad; tot.dead += z.dead; last = max(last, la); for (int i = 0; i < 41; i++) hist[i] += h[i];
    });
    for (auto &t : th) t.join();
    vector<u64> zc(nn), hi(nn); for (int k : cyc) for (size_t n = 0; n < nn; n++) { zc[n] += (st[2*k][n] != st[2*k-1][n]) + (st[2*k+1][n] != st[2*k][n]); hi[n] += st[2*k][n] + st[2*k+1][n]; }
    u64 t0 = 0, t1 = 0; for (size_t n = 0; n < nn; n++) t0 += zc[n], t1 += tot.tc[n];
    printf("%d cycles, %zu nets: transitions %llu without delays, %llu with (%.2fx); latest at %dps; %llu short pulses died\n", used, nn, t0, t1, (double)t1 / t0, last, tot.dead);
    int shown = 0, bn = 0; for (size_t n = 0; n < nn; n++) if (tot.badn[n]) { bn++; if (shown++ < 12) printf("  differs: %s %llu times\n", name[n].c_str(), tot.badn[n]); }
    printf("end values that differ from the recording: %llu, on %d nets\n", tot.bad, bn);
    for (int z = 0; z < 2; z++) {
        ofstream o(string(a[4]) + (z ? "_zero.saif" : ".saif")); u64 D = (u64)used * 10;
        o << "(SAIFILE\n(SAIFVERSION \"2.0\")\n(DIRECTION \"backward\")\n(DIVIDER / )\n(TIMESCALE 1 ns)\n(DURATION " << D << ")\n(INSTANCE user_project_wrapper\n(NET\n";
        for (size_t n = 0; n < nn; n++) {
            if (name[n].find('/') != string::npos) continue;   // not allowed in a SAIF name; OpenSTA estimates these few
            string e; for (char ch : name[n]) { if (!isalnum(ch) && ch != '_') e += '\\'; e += ch; }
            o << "(" << e << " (T0 " << D - hi[n] * 5 << ") (T1 " << hi[n] * 5 << ") (TX 0) (TC " << (z ? zc[n] : tot.tc[n]) << ") (IG 0))\n";
        }
        o << ")\n)\n)\n";
    }
    return tot.bad != 0;
}
