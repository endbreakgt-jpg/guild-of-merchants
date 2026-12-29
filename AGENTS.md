# Guild of Merchants

- 日本語で協議・報告する。構想相談では意見交換を優先し、依頼のない編集を始めない。
- 作業の入口は [はじめに](others/はじめに.txt)。[引継](others/引継.txt)で現在地を確認し、対象PRの最新head・仕様・検証票・関連コードを優先。ユーザー提示の新しい差分を勝手に上書きしない。
- 承認範囲と指定ブランチを守る。並行担当は[変更境界](others/並行作業ルール.txt)を確認。mainへの統合は責任者。秘密情報・生成キャッシュは登録しない。
- Godot 4.3、GDScriptはスペース、三項演算子なし。[環境確認](tools/godot/README.md)に従い版を記録。
- 経済検証は[試験規約](others/tests/economy_test_policy.txt)と個別検証票に従う。新規実走前に既存結果・原本の再利用可否を確認し、対応範囲では[Economy Test Lab](tools/economy_test_lab/README.md)を優先する。
- 必須試験と失敗の根拠を保持する。未実施・対象外・headless・実画面を区別。大きなログは集計から該当行を追い、回答には結論と未解決点を残す。
