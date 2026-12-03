import json
import matplotlib; matplotlib.use("Agg")
import matplotlib.pyplot as plt, numpy as np
a={x['nome']:x for x in json.load(open('analise2.json'))}
w={d['nome']:d['parede_s'] for d in json.loads(open('resumo-execucoes.json',encoding='utf-8-sig').read())}
C={'pinado':'#d9480f','economia':'#1c7ed6'}
fig,ax=plt.subplots(1,3,figsize=(17,5.2))
# repeticao
for k,m in enumerate(("pinado","economia")):
    v=[a[f"rep-{m}-{i}"]['motor_s'] for i in (1,2,3)]
    ax[0].bar(np.arange(3)+(k-.5)*.38,v,.38,color=C[m],label=m)
    for i,t in enumerate(v): ax[0].text(i+(k-.5)*.38,t+3,f"{t:.0f}",ha='center',fontsize=8)
ax[0].set_xticks(range(3)); ax[0].set_xticklabels(['exec. 1','exec. 2','exec. 3']); ax[0].set_ylim(0,380); ax[0].set_ylabel('segundos (motor, amostra de 1 min)'); ax[0].set_title('Repeticao x3 (alternando os modos)'); ax[0].legend()
# cache
for k,m in enumerate(("pinado","economia")):
    base=np.mean([a[f"rep-{m}-{i}"]['motor_s'] for i in (1,2,3)])
    v=[a[f"cache-{m}-8"]['motor_s'],base,a[f"cache-{m}-16"]['motor_s']]
    ax[1].bar(np.arange(3)+(k-.5)*.38,v,.38,color=C[m],label=m)
    for i,t in enumerate(v): ax[1].text(i+(k-.5)*.38,t+3,f"{t:.0f}",ha='center',fontsize=8)
ax[1].set_xticks(range(3)); ax[1].set_xticklabels(['8 slots','12 slots (media das 3)','16 slots']); ax[1].set_ylim(0,380); ax[1].set_title('Cache de experts na VRAM (1 min de audio)'); ax[1].legend()
# fila x cli
labs=['~10 s','~30 s','~1 min','~5 min']; am=['10s','30s','60s','300s']
r1=json.load(open('../teste60/analise.json')); r1={x['nome']:x for x in r1}
x=np.arange(4); wd=.2
sers=[('CLI pinado',[r1[f"pinado-{s}"]['motor_s'] for s in am],'#d9480f','//'),('fila pinado',[a[f"fila-pinado-{s}"]['motor_s'] for s in am],'#d9480f',''),('CLI economia',[r1[f"economia-{s}"]['motor_s'] for s in am],'#1c7ed6','//'),('fila economia',[a[f"fila-economia-{s}"]['motor_s'] for s in am],'#1c7ed6','')]
for i,(n,v,c,h) in enumerate(sers):
    ax[2].bar(x+(i-1.5)*wd,v,wd,color=c,hatch=h,alpha=.85 if h=='' else .55,label=n,edgecolor='white')
ax[2].set_xticks(x); ax[2].set_xticklabels(labs); ax[2].set_yscale('log'); ax[2].set_ylabel('segundos (log)'); ax[2].set_title('Fila (modelo carregado 1x) x CLI (1 carga por amostra)'); ax[2].legend(fontsize=8); ax[2].grid(alpha=.25,which='both',axis='y')
fig.tight_layout(); fig.savefig('grafico-rodada2.png',dpi=110)
