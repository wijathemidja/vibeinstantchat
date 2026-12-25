#!/usr/bin/env python3
"""Turns Marqo/nsfw-image-detection-384 (Apache-2.0) into app/assets/look.bin.

    curl -LO https://huggingface.co/Marqo/nsfw-image-detection-384/resolve/0c26ec22111b83f106d72a55f611ec35962bcb65/model.safetensors
    uv run --with numpy tools/look_model.py model.safetensors app/assets/look.bin

The result is every weight as a 16-bit float, in the order of Model in
packages/vibeinstantchat_crypto/src/look.c. That is half the size of the original.
"""
import hashlib, json, struct, sys
import numpy as np

WANT = '6bf2e0f64a1d20169736c2836e3a787b12379fdc08ba87f7d94a7a3d58eeefce'
data = open(sys.argv[1], 'rb').read()
if hashlib.sha256(data).hexdigest() != WANT: sys.exit('this is not the expected model')
n = struct.unpack('<Q', data[:8])[0]
head = json.loads(data[8:8 + n])


def get(name):
    a, b = head[name]['data_offsets']
    return np.frombuffer(data[8 + n + a:8 + n + b], '<f4').reshape(head[name]['shape'])


def layer(name):  # One row per input.
    w = get(name + '.weight')
    return [w.reshape(len(w), -1).T, get(name + '.bias')]


def norm(name): return [get(name + '.weight'), get(name + '.bias')]


parts = [*layer('patch_embed.proj'), get('cls_token'), get('pos_embed')]
for i in range(12):
    b = f'blocks.{i}.'
    parts += [*norm(b + 'norm1'), *layer(b + 'attn.qkv'), *layer(b + 'attn.proj'),
              *norm(b + 'norm2'), *layer(b + 'mlp.fc1'), *layer(b + 'mlp.fc2')]
parts += [*norm('norm'), *layer('head')]
out = b''.join(p.astype('<f2').tobytes() for p in parts)
open(sys.argv[2], 'wb').write(out)
print(len(out), 'bytes, blake2b-256', hashlib.blake2b(out, digest_size=32).hexdigest())
