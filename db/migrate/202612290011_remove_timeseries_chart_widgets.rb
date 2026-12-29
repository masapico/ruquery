# frozen_string_literal: true

class RemoveTimeseriesChartWidgets < ActiveRecord::Migration[8.1]
  def up
    execute "DELETE FROM dashboard_widgets WHERE widget_type = 'timeseries_chart'"
  end

  def down
    # no-op
  end
end
