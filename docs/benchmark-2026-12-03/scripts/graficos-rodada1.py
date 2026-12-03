import csv,json,datetime
import matplotlib; matplotlib.use("Agg")
import matplotlib.pyplot as plt
rows=list(csv.DictReader(open('recursos.csv')))
for r in rows:
    for k in r:
        if k!='fase': r[k]=float(r[k])
disc=list(csv.DictReader(open('disco.csv')))
an={a['nome']:a for a in json.load(open('analise.json'))}
def hh(s): h,m,x=map(int,s.split(':')); return h*3600+m*60+x
C={'pinado':'#d9480f','economia':'#1c7ed6'}
for amo,lab in (("10s","~10 s"),("30s","~30 s"),("60s","~1 min"),("300s","~5 min")):
    fig,ax=plt.subplots(5,2,figsize=(14,15),sharex='col')
    for j,modo in enumerate(("pinado","economia")):
        n=f"{modo}-{amo}"; r=[x for x in rows if x['fase']==n]
        m=[x for x in r if x['motor_priv_gb']>0]; t0=m[0]['t_s']
        t=[x['t_s']-t0 for x in r]
        a=an[n]; marks=[(0,'motor sobe'),(a['carga_s'],'fim da carga'),(a['carga_s']+a['ref_cpu_s'],'inicio da geracao (GPU)'),(a['motor_s'],'motor termina')]
        def decor(axx):
            for xx,l in marks: axx.axvline(xx,color='gray',ls=':',lw=0.8)
            axx.grid(alpha=.25)
        a0=ax[0][j]; a0.plot(t,[x['ram_livre_gb'] for x in r],label='RAM livre',color='#2b8a3e'); a0.plot(t,[x['ram_disp_gb'] for x in r],label='RAM disponivel (com cache)',color='#74c69d',ls='--'); a0.plot(t,[x['motor_ws_gb'] for x in r],label='RAM do motor (working set)',color='#862e9c')
        a0.axhline(39.56,color='k',lw=.7,ls='-.'); a0.text(2,38,'RAM total 39,6 GB',fontsize=8); a0.set_ylabel('RAM (GB)'); a0.set_title(f"{modo.upper()} - amostra {lab} ({a['log_audio'].strip('.')} de audio)",fontweight='bold',color=C[modo]); a0.legend(fontsize=7,loc='center right'); decor(a0)
        a1=ax[1][j]; a1.plot(t,[x['vram_usada_mb']/1024 for x in r],color='#e8590c',label='VRAM usada (total, com desktop)'); a1.plot(t,[(x['vram_total_mb']-x['vram_usada_mb'])/1024 for x in r],color='#ffa94d',ls='--',label='VRAM livre'); a1.axhline(8151/1024,color='k',lw=.7,ls='-.'); a1.set_ylabel('VRAM (GB)'); a1.legend(fontsize=7,loc='center right'); decor(a1)
        a2=ax[2][j]; a2.plot(t,[x['commit_gb'] for x in r],color='#c92a2a',label='Memoria virtual em uso (commit)'); a2.plot(t,[x['virt_disp_gb'] for x in r],color='#2f9e44',label='Memoria virtual disponivel'); a2.plot(t,[x['motor_priv_gb'] for x in r],color='#862e9c',ls='--',label='Commit do motor'); a2.axhline(61.15,color='k',lw=.7,ls='-.'); a2.text(2,59.5,'limite de commit 61,2 GB',fontsize=8); a2.set_ylabel('Memoria virtual (GB)'); a2.legend(fontsize=7,loc='center right'); decor(a2)
        a3=ax[3][j]; a3.plot(t,[x['motor_cpu_pct']/100 for x in r],color='#495057',label='CPU do motor (nucleos)'); a3.set_ylabel('CPU motor (nucleos)'); b=a3.twinx(); b.plot(t,[x['gpu_util'] for x in r],color='#e67700',label='GPU %',alpha=.8); b.set_ylim(0,105); b.set_ylabel('GPU %'); a3.legend(fontsize=7,loc='upper left'); b.legend(fontsize=7,loc='upper right'); decor(a3)
        d=[x for x in disc if x['fase']==n]; d0=hh(d[0]['hora']); td=[hh(x['hora'])-d0 for x in d]
        # alinhar com o inicio do motor (aprox.: primeira queda de livre) - mostra relativo ao inicio da fase
        off=t0
        a4=ax[4][j]; a4.plot([x+0 for x in td],[float(x['disco_leit_mbs']) for x in d],color='#1864ab',label='Leitura de disco (MB/s)'); a4.set_ylabel('Disco (MB/s)'); a4.set_xlabel('segundos desde o inicio do teste (x = tempo do motor aprox.)'); a4.legend(fontsize=7,loc='upper right'); a4.grid(alpha=.25)
        # x do eixo dos 4 primeiros usa tempo relativo ao motor; para disco usa relativo a fase (mesmo inicio aprox +off)
        a4.set_xlim(a3.get_xlim())
    fig.suptitle(f"Drama 3, ref 60 s, amostra {lab}: pinado x economia (linhas pontilhadas: carga, fim da carga, inicio da geracao, fim)",fontsize=12)
    fig.tight_layout(rect=[0,0,1,.98]); fig.savefig(f"grafico-{amo}.png",dpi=110); plt.close(fig)
# resumo de tempos
fig,axs=plt.subplots(1,2,figsize=(14,5))
amos=["10s","30s","60s","300s"]; lab=["~10 s","~30 s","~1 min","~5 min"]
import numpy as np
x=np.arange(4); w=.38
for k,modo in enumerate(("pinado","economia")):
    c=[an[f"{modo}-{a}"]['carga_s'] for a in amos]; rf=[an[f"{modo}-{a}"]['ref_cpu_s'] for a in amos]; g=[an[f"{modo}-{a}"]['gen_s'] for a in amos]
    pos=x+(k-.5)*w
    axs[0].bar(pos,c,w,color='#adb5bd',label='carga do modelo' if k==0 else None); axs[0].bar(pos,rf,w,bottom=c,color='#ffd43b',label='preparo da referencia (CPU)' if k==0 else None); axs[0].bar(pos,g,w,bottom=np.array(c)+np.array(rf),color=C[modo],label=f'geracao ({modo})')
    for p,tt in zip(pos,np.array(c)+np.array(rf)+np.array(g)): axs[0].text(p,tt+8,f"{tt:.0f}s",ha='center',fontsize=8)
axs[0].set_xticks(x); axs[0].set_xticklabels(lab); axs[0].set_ylabel('segundos'); axs[0].set_title('Tempo total do motor por amostra (esq. pinado, dir. economia)'); axs[0].legend(fontsize=8)
for modo in ("pinado","economia"):
    axs[1].plot(lab,[an[f"{modo}-{a}"]['gen_s'] for a in amos],'o-',color=C[modo],label=f'geracao {modo}')
axs[1].set_ylabel('segundos de geracao (sem carga)'); axs[1].set_yscale('log'); axs[1].grid(alpha=.3); axs[1].legend(); axs[1].set_title('Geracao pura')
fig.tight_layout(); fig.savefig('grafico-tempos.png',dpi=110)
