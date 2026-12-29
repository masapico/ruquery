# frozen_string_literal: true

require_relative "test_helper"
require "net/http"
require "puma"

class SmokeTest < Minitest::Test
  include Rack::Test::Methods
  include RuQueryTestHelper

  def app
    RuQueryApp
  end

  def test_health_endpoint
    get "/health"
    assert last_response.ok?

    payload = JSON.parse(last_response.body)
    assert_equal "ok", payload["status"]
    assert_equal RUBY_VERSION, payload["ruby"]
    refute_empty payload["sqlite"]
  end

  def test_dashboard_and_static_vendor_assets
    get "/"
    assert last_response.ok?
    assert_includes last_response.body, "RuQuery"

    %w[
      /miru/vendor/dads/global.css
      /miru/vendor/dads/components/button/button.css
      /miru/vendor/chartjs/hammer.min.js
      /vendor/chart.umd.min.js
      /vendor/chartjs-plugin-zoom.min.js
      /js/timeseries.js
    ].each do |asset|
      get asset
      assert last_response.ok?, "Expected 200 for #{asset}, got #{last_response.status}"
      assert_operator last_response.body.bytesize, :>, 1000
    end
  end

  def test_puma_server_serves_http
    server = Puma::Server.new(RuQueryApp)
    server.add_tcp_listener("127.0.0.1", 0)
    port = server.connected_ports.first
    server.run

    res = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/health"))
    assert_equal "200", res.code
    assert_equal "ok", JSON.parse(res.body)["status"]
  ensure
    server&.stop(true)
  end
end
