# frozen_string_literal: true

# ==============================================================================
# services/pdf_text_reflower.rb
# ------------------------------------------------------------------------------
# pdf-reader が抽出した日本語／英語 PDF テキストから、レイアウト由来の不自然な
# 文途中の改行・誤挿入された空行を取り除き、見出し・箇条書き・段落・表を保ったまま
# 読みやすくリフロー整形する純粋関数サービス。
# ==============================================================================

module Services
  class PdfTextReflower
    # 箇条書き・項目番号・章見出しの先頭パターン
    LIST_OR_HEADING_START = /\A(?:
      [・●○■□◆◇▪▫※•‣] |
      [-*]\s+ |
      \d+(?:\.\d+)*[.\)）、\s] |
      [\(（]\d+[\)）] |
      [①-⑳] |
      [A-Za-zＡ-Ｚａ-ｚ][：:] |
      [ア-ン][.．\)）] |
      第[0-9０-９一二三四五六七八九十百]+[章節項条編] |
      【
    )/x

    SENTENCE_END = /[。．.！？!?]\z/
    CLOSING_BRACKET_END = /[）)」』】]\z/
    MID_SENTENCE_CONTINUATION_START = /\A[、。のはがをにでとへやも及又]/
    SHORT_HEADING_MAX_LEN = 28

    def self.reflow(text)
      new(text).call
    end

    def initialize(text)
      @raw = text.to_s.gsub("\r\n", "\n")
    end

    def call
      return "" if @raw.strip.empty?

      paragraphs = []
      current_line = nil
      had_blank = false

      @raw.each_line do |raw_line|
        line = raw_line.sub(/\A[ \t]+/, "").rstrip
        if line.empty?
          had_blank = true if current_line
          next
        end

        if current_line.nil?
          current_line = line
          had_blank = false
          next
        end

        if keep_line_break?(current_line, line, had_blank)
          separator = paragraph_break?(current_line, line, had_blank) ? "\n\n" : "\n"
          paragraphs << current_line
          paragraphs << separator
          current_line = line
        else
          current_line = join_lines(current_line, line)
        end
        had_blank = false
      end

      paragraphs << current_line if current_line
      paragraphs.join.strip
    end

    private

    def keep_line_break?(prev_line, curr_line, had_blank)
      return true if tabular_line?(prev_line) || tabular_line?(curr_line)
      return true if list_or_heading_start?(curr_line)
      return false if unclosed_bracket?(prev_line)
      return true if sentence_end?(prev_line)
      return true if closing_bracket_break?(prev_line, curr_line, had_blank)
      return true if short_heading_with_blank?(prev_line, curr_line, had_blank)

      false
    end

    def paragraph_break?(prev_line, curr_line, had_blank)
      return false unless had_blank
      return false if list_or_heading_start?(prev_line) && list_or_heading_start?(curr_line)

      sentence_end?(prev_line) ||
        closing_bracket_break?(prev_line, curr_line, true) ||
        short_heading_with_blank?(prev_line, curr_line, true)
    end

    def tabular_line?(line)
      line.include?("\t") || line.match?(/ {3,}/)
    end

    def list_or_heading_start?(line)
      line.match?(LIST_OR_HEADING_START)
    end

    def sentence_end?(line)
      line.match?(SENTENCE_END)
    end

    def closing_bracket_break?(prev_line, curr_line, had_blank)
      return false unless prev_line.match?(CLOSING_BRACKET_END)
      return false if curr_line.match?(MID_SENTENCE_CONTINUATION_START)

      had_blank || prev_line.include?("。")
    end

    def short_heading_with_blank?(prev_line, curr_line, had_blank)
      return false unless had_blank
      return false if prev_line.length > SHORT_HEADING_MAX_LEN
      return false if prev_line.match?(/[、,（(「『]\z/)
      return false if curr_line.match?(MID_SENTENCE_CONTINUATION_START)

      true
    end

    def unclosed_bracket?(line)
      line.count("「") > line.count("」") ||
        line.count("『") > line.count("』") ||
        line.count("（") > line.count("）") ||
        line.count("(") > line.count(")")
    end

    def join_lines(prev_line, curr_line)
      if prev_line.match?(/[A-Za-z0-9]\z/) && curr_line.match?(/\A[A-Za-z0-9]/)
        "#{prev_line} #{curr_line}"
      else
        "#{prev_line}#{curr_line}"
      end
    end
  end
end
