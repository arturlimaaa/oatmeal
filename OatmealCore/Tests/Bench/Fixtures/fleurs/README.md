<!-- Copyright 2026 Artur Lima. SPDX-License-Identifier: Apache-2.0 -->
# FLEURS fixtures

Read speech for the Bench bake-off (PRD 01 section 6). Each `<id>.flac` is one recording, and `<id>.txt` beside it is that recording's reference transcript. The id is the FLoRes sentence id, so `en-US/1665` and `pt-BR/1665` are the same sentence in two languages.

## Source and license

- Dataset: FLEURS, `google/fleurs` on Hugging Face at revision `70bb2e84b976b7e960aa89f1c648e09c59f894dd`, `test` split, configs `en_us` and `pt_br`.
- License: Creative Commons Attribution 4.0 (CC BY 4.0), https://creativecommons.org/licenses/by/4.0/. The dataset card's metadata says `cc-by-4.0`, and its text says "All datasets are licensed under the Creative Commons license (CC-BY)". Checked on 2026-10-22.
- Citation: Alexis Conneau, Min Ma, Simran Khanuja, Yu Zhang, Vera Axelrod, Siddharth Dalmia, Jason Riesa, Clara Rivera and Ankur Bapna. "FLEURS: Few-shot Learning Evaluation of Universal Representations of Speech." arXiv:2205.12446, 2022.
- These files are not part of the app. Only the test target reads them.

## Changes from the source

- Audio was converted from 16 kHz mono Float32 WAV to 16 kHz mono 16-bit FLAC with `afconvert`.
- Files are renamed from the FLEURS recording name to the sentence id.
- Each `.txt` is the `raw_transcription` column of `test.tsv`, unedited.

## Selection

Rule, applied to the two `test.tsv` files:

1. Take the sentence ids present in both `en_us` and `pt_br`, in ascending order, except 1662. Its `pt_br` recording reads the sentence twice and its reference has it once, so every engine scored about 1.0 WER on it.
2. For each id and language, take the first recording in `test.tsv` order. Skip the id if either recording is shorter than 3 s or longer than 30 s.
3. Keep the first 10 ids whose text has an ASCII digit in both languages and no vulgar fraction, then the first 10 ids with no digit in either language.

Archive checksums (SHA-256): `en_us/audio/test.tar.gz` `d9c2e37b41aacd41bc283554a0a82b5476b36887049774ecb2819dcaaa55a356`, `pt_br/audio/test.tar.gz` `968d1b68a90132ca1f044f664866418b0db0351a93601a671d5637016da4f49b`.

The 40 FLAC files total 6.77 MB.

| Id | en_us recording | Seconds | pt_br recording | Seconds |
|---|---|---|---|---|
| 1665 | `3364947814969998944.wav` | 8.28 | `5672808224396520931.wav` | 17.70 |
| 1671 | `12784232275162817860.wav` | 10.02 | `9363394407102126106.wav` | 12.90 |
| 1684 | `4496786334735634498.wav` | 10.96 | `4135892829473045494.wav` | 13.20 |
| 1685 | `1045619486290403122.wav` | 13.92 | `10682118876457325678.wav` | 14.46 |
| 1693 | `15739600005438498912.wav` | 6.66 | `12008382662525551240.wav` | 12.18 |
| 1701 | `163369145011818208.wav` | 6.90 | `8528647943187990716.wav` | 13.50 |
| 1704 | `7975383736177414509.wav` | 10.26 | `18161654904578768102.wav` | 11.52 |
| 1705 | `10550734868852131138.wav` | 10.12 | `16190708597757657980.wav` | 9.54 |
| 1710 | `3160468870562283269.wav` | 7.92 | `8270702631833355137.wav` | 14.52 |
| 1712 | `11766033532714442721.wav` | 17.46 | `1377923386553453145.wav` | 15.96 |
| 1660 | `9327483361259434782.wav` | 11.52 | `15692676274070386627.wav` | 12.48 |
| 1661 | `6917907748364342404.wav` | 6.36 | `10605163429114699143.wav` | 9.24 |
| 1663 | `3156459702070203007.wav` | 12.12 | `13198510990668946290.wav` | 15.72 |
| 1664 | `1944915261206096046.wav` | 5.40 | `7180138119699429694.wav` | 8.16 |
| 1666 | `13875708868701082683.wav` | 8.34 | `12139221096582259189.wav` | 10.08 |
| 1667 | `11554335886429174193.wav` | 14.22 | `6063459333763366943.wav` | 15.12 |
| 1668 | `5198402243598272340.wav` | 10.44 | `15902078370574389275.wav` | 12.60 |
| 1669 | `8173060820032255320.wav` | 9.14 | `6261302361455839411.wav` | 10.32 |
| 1672 | `3337787499768294195.wav` | 10.16 | `10947973843728639452.wav` | 10.86 |
| 1673 | `2637301866626572038.wav` | 10.08 | `5723772567820043528.wav` | 15.06 |
