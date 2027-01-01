#!/usr/bin/env python3
"""MLPerf Tiny's 1,000 test pictures for visual wake words, as input for run.sh:
  coco_images.py get <y_labels.csv> <dir>                            downloads the photos (COCO 2014, 161MB) to <dir>
  coco_images.py prepare <y_labels.csv> <dir> <out.npy>              int8 [1000][96][96][3], in the list's order
  coco_images.py accuracy <y_labels.csv> <vww_96_int8.tflite> <out.npy>   TensorFlow Lite's accuracy, its answers to <out>.y.npy
y_labels.csv: mlcommons/tiny, benchmark/evaluation/datasets/vww01. The photos have their own licenses (Flickr) and stay out of this
repository. MLPerf publishes its own 96x96 files (www.silabs.com, vw_coco2014_96.tar.gz); these here are shrunk by us: the whole
photo to 96x96, Pillow's bilinear filter. Needs numpy, pillow and, for accuracy, ai-edge-litert."""
import csv, os, sys
import concurrent.futures, urllib.request

def main(what, labels, *rest):
    ids = [(r[0].strip()[:12], int(r[2])) for r in csv.reader(open(labels)) if r]
    if what == 'get':
        os.makedirs(rest[0], exist_ok=True)
        def fetch(i):
            path = f'{rest[0]}/{i}.jpg'
            for attempt in range(4):
                if os.path.exists(path): return 1
                try:
                    data = urllib.request.urlopen(f'https://s3.amazonaws.com/images.cocodataset.org/val2014/COCO_val2014_{i}.jpg', timeout=30).read()
                    open(path + '.part', 'wb').write(data); os.rename(path + '.part', path)
                except OSError as e: print(i, e, file=sys.stderr)
            return int(os.path.exists(path))
        with concurrent.futures.ThreadPoolExecutor(16) as pool: n = sum(pool.map(fetch, [i for i, _ in ids]))
        print(f'{n} of {len(ids)} photos'); return n != len(ids)
    import numpy as np
    if what == 'prepare':
        from PIL import Image
        x = np.stack([np.asarray(Image.open(f'{rest[0]}/{i}.jpg').convert('RGB').resize((96, 96), Image.BILINEAR)) for i, _ in ids])
        np.save(rest[1], (x.astype(np.int16) - 128).astype(np.int8)); print(x.shape); return 0      # input scale 1/255, zero point -128
    from ai_edge_litert.interpreter import Interpreter
    net = Interpreter(rest[0]); net.allocate_tensors(); i, o = net.get_input_details()[0], net.get_output_details()[0]; y = []
    for x in np.load(rest[1]): net.set_tensor(i['index'], x[None]); net.invoke(); y.append(net.get_tensor(o['index'])[0])
    y = np.array(y); want = np.array([w for _, w in ids]); ok = y.argmax(1) == want; np.save(rest[1][:-4] + '.y.npy', y)
    print(f'TensorFlow Lite: {100 * ok.mean():.1f}% of {len(ok)} right; no person {100 * ok[want == 0].mean():.1f}%, person {100 * ok[want == 1].mean():.1f}%')

if __name__ == '__main__': sys.exit(main(*sys.argv[1:]))
