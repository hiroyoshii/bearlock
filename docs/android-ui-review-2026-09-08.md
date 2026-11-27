# Android UIレビュー：iOSスクショとの比較

> 2026-10-26整理: 本文は当時の検証記録です。旧画像・途中ログは作業ツリーから削除し、Git管理されていた証跡は固定コミットの履歴へリンクしています。整理済みのローカル出力は同梱していません。

[修正結果と新しいスクショ](android-ui-refresh-2026-09-08.md)に対応内容を記録。以下は修正前のレビューを保存しています。

2026-09-08。UI修正前の問題一覧。OSの制限能力ではなく、配置・余白・文字・操作部品を対象にする。

## 結論

画面の構成と素材は近づいたが、部品の配置ルールが揃っていない。特に「上部の対象カードが大きい」「小さなボタン内は窮屈」「重要度の低い文字まで太い」「左右の操作数でタイトル位置が変わる」が重なっている。余白を一律に減らすと小ボタンがさらに窮屈になるため、情報密度と部品内部の余白を別々に直す。

以前の「小画面・文字拡大対応済み」は操作可能性の対処までで、見た目の品質まで完了したとはいえない。文字150%の「カテゴリ」の途中改行は既存の証拠画像に残っている。

## 比較の条件と限界

- 主比較は [既存ギャラリー](../ANDROID_SCREENSHOTS.md) の日本語5画面と英語ホーム。左iOS・右Android、原寸1284×2778。Androidは428×926dp、文字100%。
- ギャラリーのiOS画像は固定された過去のCI画像。現在の [iOSホーム](../ci-screenshots/app-store-ja/02-home.png) と [繰り返し](../ci-screenshots/app-store-ja/composeRepeat.png) も目視確認し、主要構成が同じであることを確認した。日付や時刻の違いは不具合に数えない。
- Androidは2026-09-06保存のDebug比較画像と通常操作のスクショを使用。今回の実機・Play配布版を新しく撮影したレビューではない。
- iOSのホームは「保存済みの選択」というプレビュー表示、Androidはアプリ・カテゴリ・Web件数を表示。カードの高さの差すべてをAndroidの余白バグと断定しない。
- 繰り返し・ロック中の比較画像は専用プレビュー。画面上端の位置をそのまま実際のホーム画面の不具合とは扱わない。
- 静止画から操作中の揺れ・スクロールの飛びは確定できない。下記の「コードから確認できる要調査項目」と区別する。

## iOS比較で確認できる問題

P1は優先修正、P2はその次の見た目調整。いずれも今回のレビューであり、修正済みではない。

| ID / 優先度 | 箇所 | 見えている問題とiOSとの差 | 修正方針・完了条件 | 証拠 |
| --- | --- | --- | --- | --- |
| UI-01 / P1 | ホームの対象カード | Androidは件数ピル・対象一覧が大きな存在感を持ち、iOSよりカードが高い。下のフォームと予定一覧が押し下げられる。内訳データの違いも高さに寄与する | 同じ件数内訳で再比較。0件の表示や重複情報を整理し、補助情報の行間・太さを縮める。対象選択操作の押しやすさは維持 | [ホーム比較（履歴）](https://github.com/hiroyoshii/bearlock/blob/44465600fe304f1ab53b97de3a9f79180650063d/docs/qa/android-ui-parity/compare/ja/home.png) |
| UI-02 / P1 | モード切替のアイコンと文字 | iOSはアイコンと文字がまとまって中央にある。Androidはアイコンがボタン左端に寄り、文字との距離がボタンごとに違う。狭い四等分幅の中で配置が不安定 | アイコン＋文字を一つの組として中央配置。左右余白・間隔・高さを全モードで統一 | [ホーム比較（履歴）](https://github.com/hiroyoshii/bearlock/blob/44465600fe304f1ab53b97de3a9f79180650063d/docs/qa/android-ui-parity/compare/ja/home.png) |
| UI-03 / P1 | 英語モード切替 | Androidは `Date & time` だけ2行になり、隣の1行ボタンと文字の基準位置がずれる。iOSも省略表示があるため、そのまま真似るのが正解ではない | 意味の通る短いラベルか全項目共通の配置規則にする。標準幅で1項目だけ行数・高さが変わらない | [英語比較（履歴）](https://github.com/hiroyoshii/bearlock/blob/44465600fe304f1ab53b97de3a9f79180650063d/docs/qa/android-ui-parity/compare/en/home.png) |
| UI-04 / P1 | 対象カード・時間設定の文字階層 | 「保存済み」「対象一覧」「120分」などが太く、見出しと補助情報の差が小さい。特に日本語で上部が重く見える | 見出し・値・補助情報・操作の文字スタイルを分け、太字を限定。単にAndroidのフォント差として放置しない | [ホーム比較（履歴）](https://github.com/hiroyoshii/bearlock/blob/44465600fe304f1ab53b97de3a9f79180650063d/docs/qa/android-ui-parity/compare/ja/home.png) |
| UI-05 / P2 | 対象一覧の開閉行 | iOSは右端に開閉矢印、Androidは文字の直後に文字記号の矢印。行の右側に大きな未使用領域が残り、展開行としての形が弱い | 左にアイコン＋ラベル、右端に専用の開閉アイコン。行全体で操作でき、展開前後で位置が変わらない | [ホーム比較（履歴）](https://github.com/hiroyoshii/bearlock/blob/44465600fe304f1ab53b97de3a9f79180650063d/docs/qa/android-ui-parity/compare/ja/home.png) |
| UI-06 / P2 | 時間スライダー | Androidはトラックの開始・終了がプリセット列の端より内側に入る。iOSでは左端の揃い方が明快。つまみの輪郭・線の細さも周囲と違う | スライダーの実トラックと隣接部品の整列を意図的に設計。タッチ範囲を削らず余分な内側余白を調整 | [ホーム比較（履歴）](https://github.com/hiroyoshii/bearlock/blob/44465600fe304f1ab53b97de3a9f79180650063d/docs/qa/android-ui-parity/compare/ja/home.png) |
| UI-07 / P2 | 繰り返しの時刻入力 | Androidの時刻ボタンがiOSより幅・高さとも大きく、開始・終了の2行に縦の余白を多く使う。モード・曜日の小ボタンとのサイズ差が目立つ | 見えるボタンの寸法と行間を揃える。タッチ領域は確保しつつ、時刻入力だけが過大に見えない | [繰り返し比較（履歴）](https://github.com/hiroyoshii/bearlock/blob/44465600fe304f1ab53b97de3a9f79180650063d/docs/qa/android-ui-parity/compare/ja/composeRepeat.png) |
| UI-08 / P2 | ロック中カード | Androidは見出し・説明・残り時間の縦間隔がiOSより詰まり、起床時刻も濃い。全体に同じ強さで読ませてしまう | 残り時間を主役にして説明・起床時刻を補助に戻す。カード内部の間隔を調整。画面上端の差はプレビュー条件と切り分ける | [ロック中比較（履歴）](https://github.com/hiroyoshii/bearlock/blob/44465600fe304f1ab53b97de3a9f79180650063d/docs/qa/android-ui-parity/compare/ja/activeLock.png) |
| UI-09 / P2 | 確認画面の情報表と取消 | Androidは要約の行間が大きく、キャンセルは背景のない濃色文字。iOSと比べると取消操作の境界が弱い | 主操作と取消の優先度は保ちつつ、取消を操作と認識できる色・押下表現にする。要約表の余白を統一 | [確認比較（履歴）](https://github.com/hiroyoshii/bearlock/blob/44465600fe304f1ab53b97de3a9f79180650063d/docs/qa/android-ui-parity/compare/ja/confirmation.png)・[実際のシート（履歴）](https://github.com/hiroyoshii/bearlock/blob/44465600fe304f1ab53b97de3a9f79180650063d/docs/qa/android-ui-parity/interactions/confirmation-sheet.png) |
| UI-10 / P2 | アイコン全般 | 鍵・設定・編集の線幅、見かけのサイズがiOSと違う。Androidの鍵は文字より背が高く見え、設定は歯車より太陽に近い形。小さい操作ほど不統一が目立つ | 独自アイコンの線幅・描画枠・文字との上下位置を揃える。SF Symbolsそのものの移植は不要 | [ホーム（履歴）](https://github.com/hiroyoshii/bearlock/blob/44465600fe304f1ab53b97de3a9f79180650063d/docs/qa/android-ui-parity/compare/ja/home.png)・[確認（履歴）](https://github.com/hiroyoshii/bearlock/blob/44465600fe304f1ab53b97de3a9f79180650063d/docs/qa/android-ui-parity/compare/ja/confirmation.png) |

セットアップの構成は比較的近く、大きな優先修正は見つからない。ヒーローの上下位置・角丸・説明の行間は差があるが、主操作の収まりより優先する根拠は薄い。[セットアップ比較（履歴）](https://github.com/hiroyoshii/bearlock/blob/44465600fe304f1ab53b97de3a9f79180650063d/docs/qa/android-ui-parity/compare/ja/setup.png)

予定一覧の日付はiOS側でも不自然な位置で折り返している。Android側は小さな文字で1行に収まっているが、日時の長さが異なるため「Androidは切れている」とは断定しない。長い日時・文字拡大で、日付と時刻のまとまりを壊さない改行を追加検証する。

## Androidの補助スクショで確認できる問題

同条件のiOS画像がないものはiOSとの差ではなく、Android単体の問題として扱う。

| ID / 優先度 | 問題 | 修正方針・完了条件 | 証拠 |
| --- | --- | --- | --- |
| UI-11 / P1 | 320dp・文字150%で「カテゴリ」が「カテゴ / リ 0」に割れる。3つの件数ピルの高さが不揃いになり、対象カードが画面の大きな割合を占める | 等幅3列の固定をやめ、内容に応じた折り返し・縦配置へ。単語途中の改行をなくし、文字サイズを縮めず読める | [文字拡大ホーム（履歴）](https://github.com/hiroyoshii/bearlock/blob/44465600fe304f1ab53b97de3a9f79180650063d/docs/qa/android-ui-parity/accessibility/home-320dp-font150.png) |
| UI-12 / P1 | 文字拡大時、モードとプリセットの一部が横画面外に出る。横スクロールは可能でも全選択肢を把握しにくく、縦横両方のスクロールが必要 | 折り返し配置や明確なスクロールの手掛かりを比較。選択肢と現在値が見つけやすいことを確認。単なる画像端の切れを「操作不能」とは扱わない | [ホーム（履歴）](https://github.com/hiroyoshii/bearlock/blob/44465600fe304f1ab53b97de3a9f79180650063d/docs/qa/android-ui-parity/accessibility/home-320dp-font150.png)・[繰り返し（履歴）](https://github.com/hiroyoshii/bearlock/blob/44465600fe304f1ab53b97de3a9f79180650063d/docs/qa/android-ui-parity/accessibility/repeat-320dp-font150.png) |
| UI-13 / P1 | 設定・対象選択画面のタイトルが画面中央より右に寄る。編集画面でも左の「キャンセル」と右の「保存」の幅が違い、タイトルの中心が揃わない | 左右の操作領域を対称に確保するか中央独立配置。ページを切り替えてもタイトル中心が同じ | [設定（履歴）](https://github.com/hiroyoshii/bearlock/blob/44465600fe304f1ab53b97de3a9f79180650063d/docs/qa/android-ui-parity/android/ja/settings.png)・[編集（履歴）](https://github.com/hiroyoshii/bearlock/blob/44465600fe304f1ab53b97de3a9f79180650063d/docs/qa/android-ui-parity/interactions/scheduled-editor.png)・[対象選択（履歴）](https://github.com/hiroyoshii/bearlock/blob/44465600fe304f1ab53b97de3a9f79180650063d/docs/qa/android-ui-parity/interactions/targets-apps.png) |
| UI-14 / P2 | 設定画面の中央説明文が末尾「す。」だけ次行に落ちる。上部の熊・説明が大きな面積を取り、設定項目を押し下げる | 文言と行幅を調整して短い孤立行を避ける。必要な設定への到達を優先してヒーロー周辺を整理 | [設定（履歴）](https://github.com/hiroyoshii/bearlock/blob/44465600fe304f1ab53b97de3a9f79180650063d/docs/qa/android-ui-parity/android/ja/settings.png) |
| UI-15 / P2 | 対象選択は上部と固定フッターで件数表示が重複し、一覧の各アプリも個別カードで空間を使う。検索・分類・件数が積み上がって一覧領域が狭い | 件数表示の役割を整理し、一覧はまとまった行表示を検討。固定保存ボタンと検索の利便性は維持 | [対象選択（履歴）](https://github.com/hiroyoshii/bearlock/blob/44465600fe304f1ab53b97de3a9f79180650063d/docs/qa/android-ui-parity/interactions/targets-apps.png) |

## 操作中の「ぐらつき」：コードから確認できる要調査項目

| ID / 優先度 | 根拠 | 検証と対処 |
| --- | --- | --- |
| UI-16 / P1 | `Composer.kt` のモード・曜日・プリセット・開始までの±は `a.render()` を呼ぶ。`MainActivity.render()` はScrollViewを含めて作り直し、`setContentView(root)` する。スクロール位置の明示的な復元はない | 下までスクロールした状態で各操作を録画し、位置・フォーカス・押下表示の飛びを確認。該当部品だけ更新する実装を優先。発生頻度とユーザー実機での再現は未確認 |
| UI-17 / P2 | 比較画像の確認画面はフィクスチャだが、実際のDialogは高さ上限560dp。長い対象名・文字拡大・小さい縦画面の見た目を比較画像では保証できない | 実際の確認シートで長文・文字150%・横向きを撮影。確定／取消へ到達でき、項目の改行で配置が破綻しないことを確認 |

## 修正順と再レビュー条件

1. UI-16の画面全体再生成を計測し、操作中の位置を安定させる。
2. UI-11〜13の折り返し・タイトル配置を直す。
3. UI-01〜04の対象カード、モードボタン、文字階層を整える。
4. UI-05〜10、14〜15の余白・部品の見た目を調整し、UI-17を実画面で検証する。

次の比較は同じ対象数・同じ日時文字列・同じ言語と文字サイズで行う。通常ホームの今すぐ／後で／日時／繰り返し、選択詳細展開、実ロック中、実確認シート、設定、対象選択を撮る。標準幅と320dp、文字100%と150%を含める。文字拡大時は「スクロールがないこと」ではなく、読めて操作へ到達できることを条件にする。

静止画の見た目の合格と、動画での位置・フォーカスの安定を別に確認する。ブロック時の対象アプリのちらつきやランチャーアイコンの制約は、このUIレビューの範囲外。
