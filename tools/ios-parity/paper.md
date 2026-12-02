---
title: River survey field notes
authors: Ada Rivers
---

## Survey method

The river survey measured water clarity across four tributaries. The ultraviolet sentinel remained outside the reported mean.

Café and 東京 supplied comparison samples. The échantillon carried a Thai label น้ำ, including a combining mark.

The reference curve uses $x^2 + 1$. See [the gate](#gate) and the survey footnote[^sampling].

$$
Q = x^2 + 1 \tag{1}
$$

1. Measure the upstream gate.
   1. Record the repeated gate gate reading.
   2. Retain `quality_check` with the units.

<figure id="gate">
  <img src="gate.png" alt="Three-color survey image">
  <figcaption>The survey gate, viewed from above.</figcaption>
</figure>

| Site | Reading 01 | Reading 02 | Reading 03 | Reading 04 | Reading 05 | Reading 06 | Reading 07 | Reading 08 | Reading 09 | Reading 10 | Reading 11 | Reading 12 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Upstream | east-bank-sensor-01 | east-bank-sensor-02 | east-bank-sensor-03 | east-bank-sensor-04 | east-bank-sensor-05 | east-bank-sensor-06 | east-bank-sensor-07 | east-bank-sensor-08 | east-bank-sensor-09 | east-bank-sensor-10 | east-bank-sensor-11 | downstream-sentinel |

```mermaid
flowchart LR
  Headwater --> Gate --> Estuary
```

```text
CODE_OVERFLOW_SENTINEL_ABCDEFGHIJKLMNOPQRSTUVWXYZ_ABCDEFGHIJKLMNOPQRSTUVWXYZ_ABCDEFGHIJKLMNOPQRSTUVWXYZ_ABCDEFGHIJKLMNOPQRSTUVWXYZ_ABCDEFGHIJKLMNOPQRSTUVWXYZ_ABCDEFGHIJKLMNOPQRSTUVWXYZ
```

![Missing survey image](missing.png)

## Limits

This appendix exists only in the assembled reader. It should never select an unrelated PDF passage.

[^sampling]: Only duplicate field readings were used.
