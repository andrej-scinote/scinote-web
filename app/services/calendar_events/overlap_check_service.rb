# frozen_string_literal: true

module CalendarEvents
  # Finds the subjects that already have a future event overlapping any of the given time ranges
  class OverlapCheckService
    extend Service

    # ranges: [start, end) time pairs of the event being saved, sorted by start, all with the same duration
    # exclude_series_id: id of the event (series) being edited, so it does not conflict with itself
    def initialize(ranges:, subjects:, exclude_series_id: nil)
      @from = Time.current
      @ranges = ranges.select { |range| range.last > @from }
      @subjects = subjects
      @exclude_series_id = exclude_series_id
    end

    def call
      return [] if @ranges.empty? || @subjects.empty?

      to = @ranges.map(&:last).max
      subject_ids = @subjects.map(&:id)
      conflicting_ids = Set.new

      candidate_events(subject_ids, to).find_each do |event|
        event_subject_ids = event.calendar_event_subjects.map(&:subject_id) & subject_ids
        next if event_subject_ids.all? { |id| conflicting_ids.include?(id) }
        next unless overlap?(event.occurrence_ranges_between(@from, to), @ranges)

        conflicting_ids.merge(event_subject_ids)
        break if conflicting_ids.size == subject_ids.size
      end

      @subjects.select { |subject| conflicting_ids.include?(subject.id) }
    end

    private

    def candidate_events(subject_ids, to)
      events = CalendarEvent.active
                            .repository_rows_filter(subject_ids)
                            .datetime_filter(@from - 1.day, to + 1.day) # widened for full-day date columns
                            .includes(:exceptions, :calendar_event_subjects)
      return events unless @exclude_series_id

      events.where.not(id: @exclude_series_id)
            .where('calendar_events.recurring_event_id IS DISTINCT FROM ?', @exclude_series_id)
    end

    # Both lists are sorted by start and have a constant duration, so their ends are sorted too
    def overlap?(ranges_a, ranges_b)
      i = j = 0
      while i < ranges_a.size && j < ranges_b.size
        a = ranges_a[i]
        b = ranges_b[j]
        return true if a.first < b.last && b.first < a.last

        a.last <= b.last ? i += 1 : j += 1
      end
      false
    end
  end
end
