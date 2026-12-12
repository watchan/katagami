# Katagami

2D の型紙を描いて縫い合わせ、3D の人体に着せて確かめる Mac アプリです。実寸の型紙を PDF で印刷できます。

*A macOS app for drafting sewing patterns in 2D, stitching them together, draping them on a parametric 3D body, and printing them at full scale. The UI is currently Japanese only.*

![縫う前・着せた後・伸びの表示](docs/screenshot.png)

> 開発の初期段階です。ひな形の寸法は計算で出した目安で、まだ実際に縫って検証していません。布の性質も実測値ではありません。本番の布を裁つ前に、安い布で試し縫いをしてください。

## できること

- **型紙を描く** — 点と曲線の編集、長さの数値指定、ダーツ、辺ごとの縫い代、左右対称・左右連動の編集
- **縫う** — 2 本の辺を順にクリック。長さの差も表示
- **着せる** — 布のシミュレーション。着せたまま型紙や体型を変えられ、伸びている所を色で表示
- **体** — 身長・バスト・ウエスト・ヒップなどの数値から人体を生成
- **ひな形** — 体の寸法に合わせた T シャツとスカート
- **印刷** — A4 分割または 1 枚の実寸 PDF（縫い代、合印、布目、「わ」つき）

まだないもの: カバンとズボンのひな形、ボタンやファスナー、ポーズの変更、型紙の中の切り抜き。

## ビルド

macOS 14 以降と Xcode 16 以降が必要です（Apple Silicon の Mac で確認）。外部ライブラリは使っていません。

```sh
git clone https://github.com/watchan/katagami.git
cd katagami
./build.sh
open dist/Katagami.app
```

## 使い方

1. 起動すると T シャツの型紙が開きます。`Space` で着せ付けます。
2. 左の型紙を選択ツールで動かすと、着姿も変わります。
3. ファイルメニューから実寸 PDF を書き出します。

| キー | 動作 | キー | 動作 |
|---|---|---|---|
| `Q` | 選択 | `Space` | 着せる・止める |
| `W` | 点を追加 | `A` | 着せ直す |
| `E` | 曲線⇄直線 | `S` | 伸びの表示 |
| `R` | 縫う | `D` | 体の表示 |
| `T` | ペン | `F` | 全体を表示 |
| `G` | 長方形 | `X` | 削除 |

3D 画面では、ドラッグで回転（着せ付け中に布の上でドラッグすると布を引っ張る）、Shift + ドラッグで移動、スクロールで拡大縮小します。

## 開発

| 場所 | 内容 |
|---|---|
| `KatagamiCore/Model` | 型紙・縫い目・布・体の寸法。単位は cm。保存形式は JSON（拡張子 `.katagami`） |
| `KatagamiCore/Editing` | 編集操作。左右対称と左右連動を同時に反映 |
| `KatagamiCore/Geometry` | 曲線、縫い代、三角形分割、メッシュ生成 |
| `KatagamiCore/Body` | 採寸値から作る人体（距離場。表示と衝突で共用） |
| `KatagamiCore/Solver` | 布の計算（XPBD、CPU）。内側の服から順に縫う |
| `KatagamiCore/Templates` | T シャツとスカートのひな形 |
| `KatagamiCore/Exporter` | 実寸 PDF |
| `KatagamiCore/Renderer` | Metal 描画 |
| `Katagami` | アプリ画面 |
| `katacheck` | 画面なしの動作確認 |

変更したら動作確認を通してください。着せ付けの画像と PDF が `out/` に出ます。

```sh
mkdir -p out && swift run -c release katacheck out
```

不具合の報告や提案は Issues へどうぞ。

## ライセンス

[GNU General Public License v3.0 以降](LICENSE)。Copyright (C) 2026 watchan

このソフトウェアは無保証です。印刷した型紙や作った服には、このライセンスの条件は及びません。
