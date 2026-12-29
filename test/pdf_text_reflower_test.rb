# frozen_string_literal: true

require_relative "test_helper"

class PdfTextReflowerTest < Minitest::Test
  def test_reflows_mid_sentence_breaks_and_spurious_blank_lines_while_preserving_items
    raw = <<~TEXT
      及び「契約の形態」で整理した場合、以下の類型が考えられる。

      A：生成 AI システムの個別開発は実施せず、定型約款や規約等への同意によ

      りサービスを利用する。（原則、要機密情報を扱わない想定）
      B：生成 AI システムの個別開発は実施せず、定型約款や規約等への同意に加

      え、個別契約の締結を行う。
      C：生成 AI システムの個別開発を実施し、個別契約の締結を行う。

      このとき、Aに該当するケースにおいては、原則、要機密情報を取り扱わ
      ない利用を想定していることから、「6.3.2 生成 AI システムの調達時の対応

      事項」で規定する「調達チェックシート」及び「契約チェックシート」に基
      づき、調達仕様書又は契約書において要求事項等を定めることが不要かどう

      か、「調達チェックシート」及び「契約チェックシート」に記載された内容
      と矛盾がある約款項目がある等の問題がないか、を確認する必要がある。
    TEXT

    out = Services::PdfTextReflower.reflow(raw)

    assert_includes out, "A：生成 AI システムの個別開発は実施せず、定型約款や規約等への同意によりサービスを利用する。（原則、要機密情報を扱わない想定）\nB："
    assert_includes out, "B：生成 AI システムの個別開発は実施せず、定型約款や規約等への同意に加え、個別契約の締結を行う。\nC："
    assert_includes out, "「6.3.2 生成 AI システムの調達時の対応事項」で規定する"
    assert_includes out, "「契約チェックシート」に基づき、調達仕様書"
    assert_includes out, "不要かどうか、「調達チェックシート」"
  end

  def test_preserves_short_cover_headings_and_tabular_lines
    raw = <<~TEXT
          表紙タイトル



          令和8年 ガイドライン

      項目A    100    備考1
      項目B    200    備考2
    TEXT

    out = Services::PdfTextReflower.reflow(raw)
    assert_includes out, "表紙タイトル\n\n令和8年 ガイドライン"
    assert_includes out, "項目A    100    備考1\n項目B    200    備考2"
  end

  def test_joins_english_words_with_single_space
    raw = "This is a generative\nAI procurement\nguideline."
    assert_equal "This is a generative AI procurement guideline.", Services::PdfTextReflower.reflow(raw)
  end
end
