# -*- coding: utf-8 -*-
"""Compatibility shims: import this BEFORE `deltasigma`.

python-deltasigma 0.2.2 is from 2015 (a port of Schreier's MATLAB Delta Sigma Toolbox)
and uses APIs removed since then:
  * numpy aliases np.float / np.int / np.bool / np.object / np.str (removed in numpy 1.24),
  * fractions.gcd (removed in Python 3.9),
  * collections.Iterable / Mapping / ... (moved to collections.abc in 3.10),
  * scipy.signal.hann / hamming / ... (moved to scipy.signal.windows in scipy 1.13),
  * scipy.signal.step2 / impulse2 (removed).

Shimming in this module keeps site-packages untouched. Verified with
Python 3.10.6 / numpy 1.25.1 / scipy 1.15.3 / deltasigma 0.2.2.
"""
import collections
import collections.abc
import fractions
import math
import warnings

import numpy as np
import scipy.signal as sig
import scipy.signal.windows as sw

warnings.filterwarnings('ignore', category=FutureWarning)

# numpy removed aliases
for _n, _t in (('float', float), ('int', int), ('bool', bool), ('complex', complex),
               ('object', object), ('str', str), ('long', int), ('unicode', str)):
    setattr(np, _n, _t)
if not hasattr(np, 'asscalar'):
    np.asscalar = lambda a: a.item()

# fractions.gcd -> math.gcd
if not hasattr(fractions, 'gcd'):
    fractions.gcd = math.gcd

# collections ABCs -> collections.abc
for _n in ('Iterable', 'Mapping', 'MutableMapping', 'Sequence', 'MutableSequence',
           'Set', 'MutableSet', 'Callable', 'Hashable', 'Sized', 'Container',
           'Iterator', 'Generator'):
    if not hasattr(collections, _n):
        setattr(collections, _n, getattr(collections.abc, _n))

# window functions moved to scipy.signal.windows
for _w, _f in (('hann', sw.hann), ('hamming', sw.hamming), ('hanning', sw.hann),
               ('blackman', sw.blackman), ('kaiser', sw.kaiser), ('bartlett', sw.bartlett)):
    if not hasattr(sig, _w):
        setattr(sig, _w, _f)

# step2 / impulse2 were aliases of step / impulse
for _a, _b in (('step2', 'step'), ('impulse2', 'impulse')):
    if not hasattr(sig, _a) and hasattr(sig, _b):
        setattr(sig, _a, getattr(sig, _b))

# ---------------------------------------------------------------------------
# stuffABCD for the CRFF form, numpy-1.25 safe.
#
# deltasigma's own stuffABCD does `ABCD[subdiag] = ...` where subdiag is a *list*
# of two index arrays.  Old numpy treated that as advanced indexing; numpy 1.25
# converts the ragged list into a single 2-D index array and the assignment
# fails (indexing result shape (2,2,7)).  Converting the list to a tuple fixes
# it.  The arithmetic is copied 1:1 from deltasigma/_stuffABCD.py (CRFF branch).
# ---------------------------------------------------------------------------
def stuffABCD_crff(a, g, b, c):
    from deltasigma._utils import diagonal_indices
    a = np.atleast_2d(a)
    b = np.atleast_2d(b)
    c = np.atleast_2d(c)
    g = np.atleast_2d(g)
    order = a.shape[1]
    odd = order % 2
    even = 1 - odd
    ABCD = np.zeros((order + 1, order + 2))
    if b.shape[1] < order + 1:
        b = np.hstack((b, np.zeros((1, order + 1 - b.shape[1]))))
    ABCD[:, order] = b[0, :order + 1]
    ABCD[0, order + 1] = -c[0, 0]
    ABCD[tuple(diagonal_indices(ABCD[:order, :order]))] = np.ones(order)
    subdiag = [i[:order - 1:2] for i in diagonal_indices(ABCD, -1)]
    ABCD[tuple(subdiag)] = c[0, 1:order:2]
    if even:
        multg = np.arange(0, order, 2)
        ABCD[multg, :] = ABCD[multg, :] - np.dot(np.diag(g.reshape(-1)),
                                                 ABCD[multg + 1, :])
    elif order >= 3:
        supdiag = [i[1:order:2] for i in diagonal_indices(ABCD[:order, :order], +1)]
        ABCD[tuple(supdiag)] = -g.reshape(-1)
    multc = np.arange(2, order, 2)
    ABCD[multc, :] = ABCD[multc, :] + np.dot(np.diag(c[0, multc]),
                                             ABCD[multc - 1, :])
    ABCD[order, :order:2] = a[0, :order:2]
    for i in range(1, order, 2):
        ABCD[order, :] = ABCD[order, :] + a[0, i] * ABCD[i, :]
    return ABCD
