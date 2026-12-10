# frozen_string_literal: true

module CalendarEvents
  # Deletes an event. For an event that is part of a recurring series the scope decides what is deleted:
  #   this      - only that occurrence (stored as a cancelled exception),
  #   following - that and following occurrences (ends the series before the occurrence),
  #   all       - the whole series including its exceptions.
  class DestroyService
    extend Service

    def initialize(event:, scope: nil, occurrence_start_at: nil)
      @event = event
      @scope = scope.to_s
      @occurrence_start_at = occurrence_start_at
    end

    def call
      return @event.destroy! if @scope.blank? || !@event.part_of_series?

      ActiveRecord::Base.transaction do
        @target = OccurrenceTarget.resolve!(@event, @occurrence_start_at)

        case @scope
        when 'this' then cancel_occurrence!
        when 'following' then destroy_following!
        when 'all' then @target.series.destroy!
        else raise ArgumentError, "Invalid scope: #{@scope}"
        end
      end
    end

    private

    def cancel_occurrence!
      exception = @target.existing_exception || @target.series.build_exception(@target.key)
      exception.update!(cancelled: true)
    end

    def destroy_following!
      @target.destroy_exceptions_from_here!
      return @target.series.destroy! if @target.first?

      @target.series.truncate_before!(@target.key)
    rescue ArgumentError
      raise ArgumentError, 'Invalid occurrence'
    end
  end
end
