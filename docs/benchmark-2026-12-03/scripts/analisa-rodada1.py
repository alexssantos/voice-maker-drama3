import csv,json,statistics as st,re
rows=list(csv.DictReader(open('recursos.csv')))
for r in rows:
    for k in r:
        if k!='fase': r[k]=float(r[k])
disc=list(csv.DictReader(open('disco.csv')))
import datetime
res=[]
runs=["pinado-10s","pinado-30s","pinado-60s","pinado-300s","economia-10s","economia-30s","economia-60s","economia-300s"]
wall={d['nome']:d['parede_s'] for d in json.load(open('resumo-execucoes.json'))}
for n in runs:
    r=[x for x in rows if x['fase']==n]
    m=[x for x in r if x['motor_priv_gb']>0]
    t0=m[0]['t_s']; t1=m[-1]['t_s']
    # carga: ate 1a janela de 3 amostras com cpu>=400
    tc=None
    for i in range(len(m)-2):
        if all(x['motor_cpu_pct']>=400 for x in m[i:i+3]): tc=m[i]['t_s'];break
    tg=None
    for i in range(len(m)):
        if m[i]['gpu_util']>=50 and (tc is None or m[i]['t_s']>=tc): tg=m[i]['t_s'];break
    g=[x for x in m if tg and x['t_s']>=tg]
    log=open(n+'.log',encoding='utf-8',errors='replace').read()
    mm=re.search(r'Áudio gerado: (\d+) trechos em (\S+) · áudio bruto (\S+)',log)
    tt=re.search(r'total (\S+)\.',log)
    res.append(dict(nome=n,parede=wall[n],motor_s=round(t1-t0,1),carga_s=round(tc-t0,1) if tc else None,ref_cpu_s=round(tg-tc,1) if tc and tg else None,gen_s=round(t1-tg,1) if tg else None,
      ram_livre_min=min(x['ram_livre_gb'] for x in r),ram_disp_min=min(x['ram_disp_gb'] for x in r),commit_max=max(x['commit_gb'] for x in r),virt_disp_min=min(x['virt_disp_gb'] for x in r),
      vram_max=max(x['vram_usada_mb'] for x in r),ws_max=max(x['motor_ws_gb'] for x in r),priv_max=max(x['motor_priv_gb'] for x in r),
      cpu_gen=round(st.mean(x['motor_cpu_pct'] for x in g),0) if g else None,gpu_gen=round(st.mean(x['gpu_util'] for x in g),0) if g else None,sis_cpu_gen=round(st.mean(x['cpu_sis_pct'] for x in g),0) if g else None,
      log_audio=mm.group(3) if mm else None,log_gerado=mm.group(2) if mm else None,log_total=tt.group(1) if tt else None))
    d=[x for x in disc if x['fase']==n]
    res[-1]['disco_leit_gb']=round(sum(float(x['disco_leit_mbs']) for x in d)*1.5/1024,1)
    res[-1]['disco_pico_mbs']=max(float(x['disco_leit_mbs']) for x in d)
    res[-1]['paginas_in_pico']=max(float(x['paginas_entrada_s']) for x in d)
    res[-1]['pagefile_pico']=max(float(x['pagefile_uso_pct']) for x in d)
json.dump(res,open('analise.json','w'),indent=1)
for x in res: print(x)
