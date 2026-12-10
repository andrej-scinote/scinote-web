# frozen_string_literal: true

# One occurrence of a calendar event, as drawn in the calendar. Recurring series are expanded into
# occurrences on the server, so the calendar only draws one-time events.
class CalendarEventOccurrenceSerializer < CalendarEventSerializer
  Occurrence = Struct.new(:event, :start)

  type 'calendar_events'
  attribute :calendar_event_id

  def initialize(occurrence, options = {})
    @occurrence_start = occurrence.start
    super(occurrence.event, options)
  end

  # Unique per occurrence: the JSON:API adapter merges resources with the same type and id.
  # Only digits and dashes, because schedule-x uses event ids in CSS selectors.
  def id
    object.recurring? ? "#{object.id}-#{object.occurrence_key(@occurrence_start).to_i}" : object.id
  end

  def calendar_event_id
    object.id
  end

  def occurrence_start_at
    object.recurring? ? format_occurrence(@occurrence_start) : super
  end

  private

  def start_at
    @occurrence_start
  end

  def end_at
    @occurrence_start + object.duration
  end
end
