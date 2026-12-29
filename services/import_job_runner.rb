# frozen_string_literal: true

# ==============================================================================
# services/import_job_runner.rb
# ------------------------------------------------------------------------------
# 大きなファイルをバックグラウンドスレッドで取り込むための簡易ジョブランナー。
#
# - アップロードされた一時ファイル（リクエスト終了で消える）を db/tmp_imports/ へ退避
# - 二重取り込みチェックと ImportBatch(pending) 作成まではリクエスト中に同期実行し、
#   重複エラーなどは即座に画面へ返す
# - 取り込み本体（Importer#perform!）は別スレッドで実行し、進捗はプロセス内メモリで共有
#   （トランザクション中の DB 更新は他の接続から見えないため）
#
# 外部のジョブキューを使わないオフライン単一プロセス向けの構成です。
# サーバー停止で中断されたバッチは、次回起動時に ImportBatch.fail_interrupted! で失敗扱いになります。
# ==============================================================================

require "fileutils"
require "securerandom"
require "uri"

module Services
  class ImportJobRunner
    STAGING_DIR = File.join(RuQuery::ROOT, "db", "tmp_imports")

    @progress = {}
    @threads = {}
    @mutex = Mutex.new

    class << self
      # アップロードサイズがしきい値以上ならバックグラウンド取り込みにする
      def async?(path)
        File.size(path) >= RuQuery.async_import_threshold
      rescue SystemCallError
        false
      end

      # Rack の一時ファイルを退避先へコピーし、そのパスを返す（拡張子は元ファイル名に合わせる）
      def stage(upload_path, original_name)
        FileUtils.mkdir_p(STAGING_DIR)
        ext = File.extname(original_name.to_s).downcase.gsub(/[^a-z0-9.]/, "")
        dest = File.join(STAGING_DIR, "#{Time.now.strftime('%Y%m%d%H%M%S')}_#{SecureRandom.hex(6)}#{ext}")
        FileUtils.cp(upload_path, dest)
        dest
      end

      # 退避済みファイルを読む Importer を受け取り、バックグラウンドで取り込みを開始する。
      # 二重取り込み等で開始できない場合は例外をそのまま送出する（退避ファイルは削除）。
      def start(importer, staged_path:)
        batch = begin
          importer.prepare_batch!
        rescue StandardError
          FileUtils.rm_f(staged_path)
          raise
        end

        update_progress(batch.id, message: "取り込みの開始を待っています")
        importer.progress_callback = ->(**info) { update_progress(batch.id, **info) }

        thread = Thread.new do
          Thread.current.name = "ruquery-import-#{batch.id}" if Thread.current.respond_to?(:name=)
          Thread.current.report_on_exception = false
          ActiveRecord::Base.connection_pool.with_connection do
            importer.perform!(batch)
          end
        rescue StandardError => e
          # 失敗内容は Importer#perform! が ImportBatch に記録済み。コンソールにも残しておく
          warn "[RuQuery] Background import ##{batch.id} failed: #{e.class}: #{e.message}"
        ensure
          FileUtils.rm_f(staged_path)
          @mutex.synchronize do
            @progress.delete(batch.id)
            @threads.delete(batch.id)
          end
        end

        @mutex.synchronize { @threads[batch.id] = thread }
        batch
      end

      def update_progress(batch_id, message:, done: nil, total: nil)
        @mutex.synchronize do
          @progress[batch_id] = { message: message.to_s, done: done, total: total, updated_at: Time.now }
        end
      end

      def progress_for(batch_id)
        @mutex.synchronize { @progress[batch_id]&.dup }
      end

      def running?(batch_id)
        @mutex.synchronize { @threads[batch_id]&.alive? } || false
      end

      # テストや終了処理用: 指定バッチのスレッド終了を待つ
      def wait(batch_id, timeout: 30)
        thread = @mutex.synchronize { @threads[batch_id] }
        thread&.join(timeout)
      end

      # /api/imports/:id/status 用の状態ハッシュ
      def status_payload(batch)
        progress = progress_for(batch.id)
        percent = if progress && progress[:total].to_i.positive?
                    ((progress[:done].to_f / progress[:total]) * 100).clamp(0, 100).round
                  end

        {
          id: batch.id,
          file_name: batch.file_name,
          source_type: batch.source_type,
          status: batch.status,
          finished: !batch.pending?,
          running: running?(batch.id),
          record_count: batch.record_count.to_i,
          error_message: batch.error_message.to_s,
          message: progress ? progress[:message] : (batch.pending? ? "処理中…" : nil),
          done: progress&.dig(:done),
          total: progress&.dig(:total),
          percent: percent,
          result_url: result_url(batch)
        }
      end

      # 取り込み完了後に結果を確認できる画面の URL
      def result_url(batch)
        return nil unless batch.success?

        case batch.source_type
        when "app_log" then "/logs?batch_id=#{batch.id}"
        when "document_file"
          doc = batch.documents.first
          doc ? "/documents/#{doc.id}" : "/documents"
        else
          dataset = Metric.where(import_batch_id: batch.id).pick(:dataset_name)
          dataset ? "/records?dataset=#{URI.encode_www_form_component(dataset)}" : "/records"
        end
      end
    end
  end
end
