# Godot 4.3 開発・検証環境

Guild of Merchants の基準実行エンジンは **Godot 4.3.stable.official.77dcf97d8（通常版、GDScript）**。
実行環境に標準搭載される Godot は作業環境や時期によって異なる。エンジンの自動更新・運用変更を前提にせず、各作業セッションで実際に使用する版を確認する。ゲーム・project.godot のバージョンは本手順では変更しない。

## Linux / Bash

リポジトリ直下で、検証を開始する前に以下を実行する。

```bash
G="$(bash tools/godot/resolve_godot43.sh)" || exit 1
"$G" --version
```

標準出力は実行ファイルの絶対パス1行。処理状況は標準エラーに出るため、取得に失敗した場合は上記のとおり終了コードを確認する。
スクリプトは次の順で確認する。

1. 明示した `GODOT_BIN`（指定があればこの実行ファイルだけを確認）。
2. 共通キャッシュ（既定は `${XDG_CACHE_HOME:-$HOME/.cache}/guild-of-merchants/godot/4.3-stable`）。
3. 過去の ENV-0 導入先（`$HOME/.local/share/godot/4.3-stable`）、既知の /opt の配置、PATH 上の Godot 実行ファイル。
4. 適合版がなければ、Linux x86_64 では公式 ZIP をダウンロードし固定 SHA-512 値と照合。展開した実行ファイルの版を確認してからキャッシュへ配置。

既存の実行ファイルは `--version` で選別する。新規ダウンロード時は公式チェックサムで ZIP を照合する。既存ファイルの入手経路が不明なら正規配布から再取得する。キャッシュの保存がセッションを越えて保証されるわけではない。消失した場合は同じ手順を再実行する。

### 既存の実行ファイルを明示する場合

```bash
GODOT_BIN=/absolute/path/to/Godot_v4.3-stable_linux.x86_64
export GODOT_BIN
G="$(bash tools/godot/resolve_godot43.sh --check)" || exit 1
"$G" --version
```

`GODOT_BIN` が不正なパスまたは別バージョンの場合は失敗する。指定の誤りを修正するか、`unset GODOT_BIN` 後に通常手順で再探索する。
`--check` は既存の実行ファイルだけを探し、ネットワークへのアクセスもキャッシュ作成も行わない。

必要に応じて `GODOT_CACHE_DIR` でリポジトリ外の共有キャッシュディレクトリを指定する。可能なら作業セッション間で同じ場所を利用する。
自動取得は Linux x86_64 のみ。その他の環境は公式の適合する実行ファイルを利用する。
システムの PATH・既存の godot シンボリックリンク・project.godot は変更しない。
エンジン本体、ZIP、キャッシュは GitHub にコミットしない。

### 公式取得先と照合値

- 配布先 [Godot 4.3-stable リリース](https://github.com/godotengine/godot-builds/releases/tag/4.3-stable)
- [Linux x86_64 ZIP](https://github.com/godotengine/godot-builds/releases/download/4.3-stable/Godot_v4.3-stable_linux.x86_64.zip)
- [公式 SHA512-SUMS.txt](https://github.com/godotengine/godot-builds/releases/download/4.3-stable/SHA512-SUMS.txt)
- SHA-512（上記 Linux ZIP）`fd52bb4ba8acc30ca5accd1c566d470ad7282f891ccc0995dfafabcf92bcf76280ce182bf9d80ebd885f3ed2165d01e1fc3f2928436b15498dfbd98656c2a45a`

この照合値は PR #87 レビューの公式 ZIP 取得・照合実績と一致する。SHA-256 は ENV-0 より前の既存経済検証記録でも同一の ZIP として確認されている。
取得には Bash、curl、unzip、sha512sum、基本的な Linux コマンド、書込み可能なキャッシュとネットワーク接続が必要。TLS 検証を無効化したり、非公式の配布先を使ったりする必要はない。

## Windows

既存の Godot 4.3 をそのまま利用する。PowerShell の例（実際の配置に合わせる）。

```powershell
$Godot = 'C:\Godot_v4.3-stable_win64.exe\Godot_v4.3-stable_win64.exe'
& $Godot --version
```

通常版の実行ファイルがなければ上記の公式リリースから Windows 版を取得し、対応する公式チェックサムと照合する。Linux 自動取得スクリプトは Windows へのインストールを行わない。

## 検証の開始・再現

対象ブランチとコード SHA、必要なリソース、試験条件を確認する。
Linux での起動の例（対象プロジェクトを必要に応じてインポートしてから実行）。

```bash
G="$(bash tools/godot/resolve_godot43.sh)" || exit 1
"$G" --version
"$G" --headless --path . --editor --import
"$G" --headless --path . --quit-after 120
```

実際の試験は各工程の検証票・再現手順に従う。従来の `G=/absolute/path/...` は上で得た `G` に置換し、`godot --headless ...` のような例も `"$G" --headless ...` として実行する。既存 runner が `G` を環境変数で指定する形式なら `export G`。Python 等の `--godot` には `"$G"` を指定する。
経済試験で XDG_DATA_HOME / XDG_CONFIG_HOME / XDG_CACHE_HOME を分離する場合には、分離環境を設定する前に共通エンジンを解決し、取得済みの絶対パスを使う。

既存のインポートエラーと今回変更の構文・実行エラーを区別する。4.3 の全インポートに失敗しても、必要なキャッシュ・リソースが揃っていて限定 headless 試験が正しく実行できる場合は続行可能。全インポート成功、ヘッドレス起動成功、Windows 実画面成功を区別して記録する。代替画像/フォント等を用いた場合は明記し、稼働データ・本体コード・試験条件を勝手に変えない。

## 4.3 が確保できない場合

まず上記の確認・公式取得を試みる。ネットワーク、権限、容量、実行ファイルの不一致等で取得・実行不能なら、理由と実際に使ったエンジンの完全な版を報告する。利用可能な別版で実装・暫定検証を続けてよい。

- 別版で合格した項目は別版での結果として記録し、Godot 4.3 は未実施と記す。
- レビュー担当は 4.3 で未実施の必須項目・影響範囲の代表試験を補完する。実装側の既存結果を無条件に全再実行する必要はない。
- 基準版と別版の経済結果を比較する場合、エンジン差による JSON 表現・ハッシュの違いを区別し、同一版の旧新比較を優先する。異版検証だけで 4.3 保証としない。
- 4.3 での確認が最後までできない場合、残リスク・必要な検証・マージ判断を責任者へ明示する。マージの自動制限や新しい承認手順は設けない。

参照: [開発開始・引継運用ルール](../../others/はじめに.txt)、[並行作業ルール](../../others/並行作業ルール.txt)、[経済テスト運用](../../others/tests/economy_test_policy.txt)、[ENV-0 の既存導入記録](../../others/tests/gom_env0_environment_check_2026-12-14.txt)。
