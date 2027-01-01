#!/usr/bin/env python3
"""Keyword-spotting accuracy of the INT8 model, with MLPerf Tiny's own data
pipeline (get_dataset.py: Speech Commands v2 test split -> MFCC), its own
input quantization (make_bin_files.py: int8(x / scale + zero_point),
truncating), and TFLite's reference kernels (BUILTIN_REF), which kws.c
matches bit for bit.

  accuracy.py <mlperf keyword_spotting dir> <data_dir> <model.tflite> <out.bin> [y_labels.csv] [--test-only]

--test-only downloads and prepares only the test clips (0.1GB), not the training set (2.3GB).

Writes every test clip as a record for kws.c's host checker: 490 input bytes
+ TFLite's 12 outputs. Prints top-1 accuracy over MLPerf's 1,000-clip
benchmark set (the first 1,000 test clips, as make_bin_files.py takes them)
and over the whole test split. With y_labels.csv (MLPerf's list for that
set), also checks that the first 1,000 labels match it in order.
"""
import os
import sys

test_only = '--test-only' in sys.argv
if test_only:
    sys.argv.remove('--test-only')
kws_dir, data_dir, model, out_path = sys.argv[1:5]
labels_csv = sys.argv[5] if len(sys.argv) > 5 else None
sys.path.insert(0, kws_dir)
sys.argv = [sys.argv[0], '--data_dir', data_dir, '--tfl_file_name', model, '--target_set', 'test']

import numpy as np
import tensorflow as tf
import get_dataset as kws_data
import kws_util

if test_only:       # the same dataset code, without the other two splits; get_dataset.py gets the test clips in their place, unused
    import hashlib
    import urllib.request
    import tensorflow_datasets as tfds
    builder = tfds.builder_cls('speech_commands')
    url = sys.modules[builder.__module__]._TEST_DOWNLOAD_PATH_
    archive = os.path.join(data_dir, 'speech_commands_test.tar.gz')

    def only_test(self, dl):
        if not os.path.exists(archive):
            os.makedirs(data_dir, exist_ok=True)        # the same file over https
            urllib.request.urlretrieve(url.replace('http://', 'https://storage.googleapis.com/'), archive)
        with open(archive, 'rb') as f:
            assert hashlib.file_digest(f, 'sha256').hexdigest() == self.url_infos[url].checksum, f'{archive}: wrong checksum'
        return [tfds.core.SplitGenerator(name=tfds.Split.TEST, gen_kwargs={'archive': dl.iter_archive(archive), 'file_list': None})]

    builder._split_generators = only_test
    load = tfds.load
    tfds.load = lambda name, split, data_dir, with_info: ([load(name, split='test', data_dir=data_dir)] * 3, None)

Flags, _ = kws_util.parse_command()
_, ds_test, _ = kws_data.get_training_data(Flags, val_cal_subset=True)

it = tf.lite.Interpreter(model_path=model,
                         experimental_op_resolver_type=tf.lite.experimental.OpResolverType.BUILTIN_REF)
it.allocate_tensors()
inp, outp = it.get_input_details()[0], it.get_output_details()[0]
scale, zp = inp['quantization']

n = correct = n1000 = correct1000 = 0
labels = []
with open(out_path, 'wb') as f:
    for dat, label in ds_test.unbatch().batch(1).as_numpy_iterator():
        dat_q = np.array(dat / scale + zp, dtype=np.int8)       # make_bin_files.py
        it.set_tensor(inp['index'], dat_q)
        it.invoke()
        y = it.get_tensor(outp['index']).reshape(-1)
        f.write(dat_q.astype(np.int8).tobytes() + y.astype(np.int8).tobytes())
        hit = int(np.argmax(y)) == int(label[0])
        n += 1
        correct += hit
        if n <= 1000:
            n1000 += 1
            correct1000 += hit
            labels.append(int(label[0]))

print(f"MLPerf benchmark set (first {n1000} test clips): top-1 {100.0 * correct1000 / n1000:.2f}% ({correct1000}/{n1000})")
print(f"whole test split: top-1 {100.0 * correct / n:.2f}% ({correct}/{n})")
if labels_csv:
    ref = [int(l.strip().split(',')[2]) for l in open(labels_csv) if l.strip()]
    same = sum(a == b for a, b in zip(labels, ref))
    print(f"labels vs MLPerf's y_labels.csv: {same}/{min(len(labels), len(ref))} identical in order")
print(f"{out_path}: {n} records (490 input bytes + TFLite's 12 outputs)")
