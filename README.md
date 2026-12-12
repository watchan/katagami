# Katagami

2D の型紙を縫い合わせ、3D の人体に着せて確かめる Mac アプリ。単位はすべて cm。

- ビルド: `./build.sh` → `dist/Katagami.app`
- 動作確認 (画面なし): `swift run -c release katacheck <画像の出力先>`（`--quick` で女性 M のみ）

## 構成
- `KatagamiCore/Model` 型紙・縫い目・布・体の寸法（保存形式は JSON、拡張子 `.katagami`）
- `KatagamiCore/Editing` 編集操作。左右対称と左右連動を同時に反映
- `KatagamiCore/Geometry` 曲線、縫い代、三角形分割、メッシュ生成
- `KatagamiCore/Body` 採寸値から作る人体（距離場。表示と衝突で共用）
- `KatagamiCore/Solver` 布の計算（XPBD、CPU）。内側の服から順に縫う
- `KatagamiCore/Templates` 体の寸法から作る T シャツとスカート
- `KatagamiCore/Exporter` 実寸 PDF（A4 分割 / 1 枚）
- `KatagamiCore/Renderer` Metal 描画
- `Katagami/` アプリ画面

## キー（左手だけで届く配置）
Q 選択 / W 点を追加 / E 曲線⇄直線 / R 縫う / T ペン / G 長方形 / Space 着せる・止める / A 着せ直す / S 伸び表示 / D 体の表示 / F 全体表示 / X 削除
