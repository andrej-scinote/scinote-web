# frozen_string_literal: true

module CalendarEvents
  # Updates an event. For an event that is part of a recurring series the scope decides what is changed:
  #   this      - only that occurrence (creates/updates an override linked to the series),
  #   following - that and following occurrences (ends the series and starts a new one),
  #   all       - the whole series (date changes shift every occurrence, overrides are kept).
  # Returns the updated event: the event itself, the override or the new series.
  class UpdateService
    extend Service

    def initialize(event:, params:, subjects:, scope: nil, occurrence_start_at: nil)
      @event = event
      @params = params.to_h.with_indifferent_access
      @subjects = subjects
      @scope = scope.to_s
      @occurrence_start_at = occurrence_start_at
    end

    def call
      if @scope.blank? || !@event.part_of_series?
        @event.assign_attributes(@params)
        return save_with_subjects!(@event)
      end

      ActiveRecord::Base.transaction do
        @target = OccurrenceTarget.resolve!(@event, @occurrence_start_at)
        @series = @target.series

        case @scope
        when 'this' then update_this!
        when 'following' then update_following!
        when 'all' then update_all!
        else raise ArgumentError, "Invalid scope: #{@scope}"
        end
      end
    end

    private

    def update_this!
      override = @target.existing_exception || @series.build_exception(@target.key)
      override.cancelled = false
      override.assign_attributes(editable_params)
      override.assign_attributes(@params.slice(*CalendarEvent::DATE_ATTRIBUTES)) if submitted_start
      override.user_ids = @params[:user_ids] if @params.key?(:user_ids)

      save_with_subjects!(override)
    end

    def update_following!
      @target.destroy_exceptions_from_here!
      return update_all! if @target.first?

      original_rule = @series.attributes.slice(*CalendarEvent::RULE_ATTRIBUTES)
      remaining = @series.repeat_count - @series.occurrences_before(@target.key).size if @series.repeat_count

      new_series = CalendarEvent.new(@series.attributes.slice(*CalendarEvent::COPIED_ATTRIBUTES))
      new_series.assign_attributes(@series.dates_at(@target.key))
      new_series.user_ids = @params.key?(:user_ids) ? @params[:user_ids] : @series.user_ids

      truncate_series!

      new_series.assign_attributes(editable_params.merge(rule_params))
      new_series.assign_attributes(shifted_dates(@target.key).first)
      # Keep the total number of occurrences when the rule was not changed
      rule_unchanged = original_rule == new_series.attributes.slice(*CalendarEvent::RULE_ATTRIBUTES)
      new_series.repeat_count = remaining if remaining && rule_unchanged

      save_with_subjects!(new_series)
    end

    def update_all!
      date_changes, delta = shifted_dates(@series.occurrence_key(@series.first_start))

      @series.assign_attributes(editable_params.merge(rule_params))
      @series.assign_attributes(date_changes)
      @series.user_ids = @params[:user_ids] if @params.key?(:user_ids)

      save_with_subjects!(@series)
      # Deleted occurrences come back with the updated series values; overrides are kept
      @series.exceptions.where(cancelled: true).destroy_all
      shift_exceptions!(delta) if delta.present? && !delta.zero?

      @series
    end

    def truncate_series!
      @series.truncate_before!(@target.key)
    rescue ArgumentError
      raise ArgumentError, 'Invalid occurrence'
    end

    def editable_params
      @params.except(*CalendarEvent::DATE_ATTRIBUTES, *CalendarEvent::RULE_ATTRIBUTES, :user_ids)
    end

    # An override form carries no series rule (overrides are one-time events), so keep the series rule
    def rule_params
      @target.override ? {} : @params.slice(*CalendarEvent::RULE_ATTRIBUTES)
    end

    # Start the submitted form was prefilled with: the occurrence, or the override's own (possibly moved) start
    def reference_start
      override = @target.override
      override ? override.occurrence_key(override.first_start) : @target.key
    end

    def submitted_full_day?
      @params[:start_date].present? && @params[:end_date].present?
    end

    def submitted_start
      submitted_full_day? ? utc_midnight(@params[:start_date]) : parse_time(@params[:start_datetime])
    end

    def submitted_end
      submitted_full_day? ? utc_midnight(@params[:end_date]) : parse_time(@params[:end_datetime])
    end

    # The user moved the edited occurrence by delta; returns dates of an event starting at base_start moved by
    # the same delta, with the submitted duration.
    def shifted_dates(base_start)
      start = submitted_start
      finish = submitted_end
      return [{}, nil] if start.nil? || finish.nil?

      delta = start - reference_start
      new_start = base_start + delta

      if submitted_full_day?
        start_date = new_start.to_date
        end_date = start_date + (finish.to_date - start.to_date).to_i.days
        [{ start_date: start_date, end_date: end_date, start_datetime: nil, end_datetime: nil }, delta]
      else
        [{ start_datetime: new_start, end_datetime: new_start + (finish - start), start_date: nil, end_date: nil }, delta]
      end
    end

    # Keeps exceptions aligned with the shifted occurrences they replace.
    # Rows are updated one by one in shift direction to avoid unique index collisions.
    def shift_exceptions!(delta)
      exceptions = @series.exceptions.order(original_start_at: delta.positive? ? :desc : :asc)
      exceptions.each do |exception|
        exception.update_column(:original_start_at, @series.occurrence_key(exception.original_start_at + delta))
      end
    end

    def save_with_subjects!(record)
      if record.new_record?
        record.sync_subjects!(@subjects) if @subjects
        record.save!
      else
        record.save!
        record.sync_subjects!(@subjects) if @subjects
        record.validate!
      end

      record
    end

    def utc_midnight(value)
      date = Date.parse(value.to_s)
      Time.utc(date.year, date.month, date.day)
    rescue ArgumentError, TypeError
      nil
    end

    def parse_time(value)
      Time.zone.parse(value.to_s)&.utc
    rescue ArgumentError, TypeError
      nil
    end
  end
end
