# frozen_string_literal: true

module CalendarEvents
  # The occurrence of a recurring series that an edit or delete applies to.
  #   series   - the locked recurring event,
  #   override - the exception that was opened, if the user opened one instead of a regular occurrence,
  #   key      - normalized start of the occurrence (see CalendarEvent#occurrence_key).
  class OccurrenceTarget
    SCOPES = %w(this following all).freeze

    attr_reader :series, :override, :key

    def self.resolve!(event, occurrence_start_at)
      series = event.recurring_event || event
      series.lock!
      override = event if event.recurring_event_id?

      # An override always targets the occurrence it replaced, even if the series rule changed since
      occurrence = override ? override.original_start_at : series.find_occurrence(parse(series, occurrence_start_at))
      key = series.occurrence_key(occurrence)
      raise ArgumentError, 'Invalid occurrence' if key.nil?

      new(series, override, key)
    end

    def self.parse(series, value)
      return if value.blank?

      series.full_day? ? Date.parse(value.to_s) : Time.zone.parse(value.to_s)
    rescue ArgumentError, TypeError, RangeError
      nil
    end

    def initialize(series, override, key)
      @series = series
      @override = override
      @key = key
    end

    def first?
      series.first_occurrence?(key)
    end

    def existing_exception
      override || series.exceptions.find_by(original_start_at: key)
    end

    def destroy_exceptions_from_here!
      series.exceptions.where(original_start_at: key..).destroy_all
    end
  end
end
