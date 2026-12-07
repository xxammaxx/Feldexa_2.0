
"""Detection potential for the remaining unpaired reference fields (lab geometry).

Uses the existing recognition_optimizer.geometry raster prototype on the same
fixture render and the pdf_geometry word boxes. Evidence only.
"""
import json, sys
from pathlib import Path
sys.path.insert(0, "tools/research/recognition_optimizer")
import cv2
from recognition_optimizer.benchmark.metrics import match_pairs
from recognition_optimizer.benchmark.runs import load_field_ground_truth, load_prediction_run
from recognition_optimizer.geometry import raster, pdf_geometry

RUN=Path(sys.argv[1]); GT=Path(sys.argv[2]); PDF=Path(sys.argv[3]); OUT=Path(sys.argv[4])
gt=load_field_ground_truth(str(GT)); run=load_prediction_run(str(RUN))
pairs=match_pairs(gt.gt_fields, run.predictions)
matched={gi for gi,_,_ in pairs}
missing=[(gi,f) for gi,f in enumerate(gt.gt_fields) if gi not in matched]

pngs=sorted(Path(sys.argv[5]).glob("page-*.png"))
geo=pdf_geometry.extract_pdf_geometry(PDF)
pages=[(cv2.imread(str(p),cv2.IMREAD_GRAYSCALE), geo.pages[i].width_pt, geo.pages[i].height_pt, geo.pages[i].words) for i,p in enumerate(pngs)]
cands=raster.detect_document_fields(pages)

def iou(a,b):
    ax,ay,aw,ah=a; bx,by,bw,bh=b
    ix=max(0,min(ax+aw,bx+bw)-max(ax,bx)); iy=max(0,min(ay+ah,by+bh)-max(ay,by))
    inter=ix*iy; union=aw*ah+bw*bh-inter
    return inter/union if union else 0
def box(f): return (f.box.x,f.box.y,f.box.width,f.box.height)
rows=[]
for gi,f in missing:
    best=None; bi=0.0
    for c in cands:
        if c.page_index!=f.page_index: continue
        if c.kind=="checkbox" and f.field_type!="checkbox": continue
        if c.kind=="text" and f.field_type=="checkbox": continue
        value=iou(box(f),c.as_tuple())
        if value>bi: bi=value; best=c
    ratio=None
    if best is not None:
        ch=float(best.evidence.get("cell_h",0) or 0)
        ratio=(best.h/ch) if ch else None
    gate=None
    if best is not None:
        if best.surface=="table_cell": gate = (ratio is not None and ratio>=0.55)
        elif best.surface=="multiline": gate = (ratio is not None and ratio>=0.50)
        else: gate = None
    cause = ("prototype_gated" if bi>=0.5 and gate is False else
             "prototype_found" if bi>=0.5 else
             "weak_geometry" if bi>=0.1 else "no_prototype")
    rows.append({"id":f.id,"page":f.page_index,"type":f.field_type,"gt":f.label,
                 "bestIoU":round(bi,3),"surface":best.surface if best else None,
                 "cellHeightRatio":None if ratio is None else round(ratio,3),
                 "gatePass":gate,"cause":cause,
                 "prototype":None if best is None else {"x":round(best.x,2),"y":round(best.y,2),
                     "w":round(best.w,2),"h":round(best.h,2),"kind":best.kind}})
OUT.write_text(json.dumps({"fixture":"wohngeld-mz-2023","missing":len(missing),"rows":rows},ensure_ascii=False,indent=1))
from collections import Counter
print(len(missing)); print(Counter(r["cause"] for r in rows))
print(Counter((r["page"],r["cause"]) for r in rows))
for r in rows: print(r["id"],r["page"],r["type"],r["bestIoU"],r["surface"],r["cellHeightRatio"],r["gatePass"],r["cause"])
