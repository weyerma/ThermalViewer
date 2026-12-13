#!/usr/bin/env python3
"""Regenerates Sources/ThermalViewer/Palettes.swift from the colour stops below.
Usage: python3 tools/gen_palettes.py   (needs numpy)"""
import numpy as np, base64, colorsys
def stops(st):
    x=np.linspace(0,1,256); st=sorted(st)
    pos=[s[0] for s in st]; out=np.zeros((256,3))
    for c in range(3): out[:,c]=np.interp(x,pos,[s[1][c] for s in st])
    return np.clip(np.round(out),0,255).astype(np.uint8)
def hue(h0,h1,cycles=1,v=None):
    x=np.linspace(0,1,256); out=[]
    for t in x:
        f=(t*cycles)%1.0 if cycles>1 else t
        h=(h0+(h1-h0)*f)%360/360
        vv=1.0 if v is None else v(t)
        out.append([round(c*255) for c in colorsys.hsv_to_rgb(h,1,vv)])
    return np.array(out,np.uint8)
grey=[(0,(0,0,0)),(1,(255,255,255))]
P=[
 ("Iron","Iron",stops([(0,(0,0,0)),(0.12,(20,0,90)),(0.3,(120,0,150)),(0.48,(200,20,90)),(0.62,(240,80,10)),(0.8,(255,170,0)),(0.93,(255,235,90)),(1,(255,255,255))])),
 ("White Hot","White Hot",stops(grey)),
 ("Black Hot","Black Hot",stops([(0,(255,255,255)),(1,(0,0,0))])),
 ("Rainbow","Regenbogen",hue(240,0)),
 ("Rainbow HC","Regenbogen HC",hue(270,0,cycles=2,v=lambda t:0.55+0.45*t)),
 ("Lava","Lava",stops([(0,(0,0,0)),(0.3,(120,0,0)),(0.55,(220,30,0)),(0.75,(255,140,0)),(0.9,(255,230,60)),(1,(255,255,255))])),
 ("Arctic","Arktis",stops([(0,(0,0,30)),(0.35,(0,60,170)),(0.6,(60,170,240)),(0.72,(200,235,255)),(0.85,(255,200,90)),(1,(255,120,0))])),
 ("Magma","Magma",stops([(0,(0,0,4)),(0.25,(80,18,123)),(0.5,(183,55,121)),(0.75,(252,137,97)),(1,(252,253,191))])),
 ("Viridis","Viridis",stops([(0,(68,1,84)),(0.25,(59,82,139)),(0.5,(33,145,140)),(0.75,(94,201,98)),(1,(253,231,37))])),
 ("Isotherm Red","Isotherme Rot",stops([(0,(0,0,0)),(0.85,(210,210,210)),(0.851,(200,0,0)),(1,(255,230,0))])),
 ("Sepia","Sepia",stops([(0,(0,0,0)),(0.5,(140,95,50)),(1,(255,240,210))])),
 ("Ocean","Ozean",stops([(0,(0,0,0)),(0.4,(0,30,110)),(0.75,(0,150,200)),(1,(220,255,255))])),
 ("Night Vision","Nachtsicht",stops([(0,(0,0,0)),(0.7,(40,200,40)),(1,(220,255,200))])),
]
lines=[]
for en,de,arr in P:
    assert arr.shape==(256,3)
    lines.append(f'        (tr("{en}", "{de}"), "{base64.b64encode(arr.tobytes()).decode()}"),')
src='''import Foundation

/// Colour palettes (256 RGB entries each), generated from colour stops by
/// tools/gen_palettes.py. Stored as base64 to keep the Swift type checker fast.
struct Palette: Identifiable {
    let id: Int
    let name: String
    let rgb: [UInt8]          // 768 bytes, R G B
}

enum Palettes {
    static let all: [Palette] = {
        var out: [Palette] = []
        for (i, entry) in raw.enumerated() {
            guard let data = Data(base64Encoded: entry.1), data.count == 768 else { continue }
            out.append(Palette(id: i, name: entry.0, rgb: [UInt8](data)))
        }
        if out.isEmpty {
            var grey = [UInt8](repeating: 0, count: 768)
            for i in 0..<256 { grey[i * 3] = UInt8(i); grey[i * 3 + 1] = UInt8(i); grey[i * 3 + 2] = UInt8(i) }
            out.append(Palette(id: 0, name: tr("Greyscale", "Graustufen"), rgb: grey))
        }
        return out
    }()

    static func palette(_ index: Int) -> Palette {
        all[max(0, min(index, all.count - 1))]
    }

    private static let raw: [(String, String)] = [
''' + "\n".join(lines) + '''
    ]
}
'''
import os
out=os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','Sources','ThermalViewer','Palettes.swift')
open(out,'w').write(src)
print('written', os.path.normpath(out))
