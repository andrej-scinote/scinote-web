# frozen_string_literal: true

class CalendarEventSerializer < ActiveModel::Serializer
  include Rails.application.routes.url_helpers
  include InputSanitizeHelper

  attributes :id, :name, :full_day, :created_by_name, :event_type, :event_sub_type,
             :start_at_string, :end_at_string, :urls, :subjects, :start_at_formatted, :end_at_formatted, :users,
             :description, :frequency, :interval, :interval_unit, :repeat_count, :repeat_until,
             :recurring_event_id, :occurrence_start_at
  attribute(:is_recurring) { object.part_of_series? }

  def full_day
    object.full_day?
  end

  def description
    return if object.description.blank?

    sanitize_input(object.description)
  end

  # Start of the series occurrence this item stands for, sent back when the occurrence is edited or deleted
  def occurrence_start_at
    format_occurrence(object.original_start_at)
  end

  def created_by_name
    object.created_by&.full_name
  end

  def start_at_formatted
    I18n.l(start_at, format: full_day ? :full_date : :full)
  end

  def end_at_formatted
    I18n.l(end_at, format: full_day ? :full_date : :full)
  end

  def start_at_string
    start_at
  end

  def end_at_string
    end_at
  end

  def users
    object.users.map do |user|
      {
        id: user.id,
        name: user.full_name
      }
    end
  end

  def subjects
    object.subjects.filter_map do |subject|
      case subject
      when RepositoryRow
        RepositoryRowSerializer.new(subject)
      end
    end
  end

  def urls
    {
      show_url: calendar_event_path(object),
      update_url: calendar_event_path(object),
      delete_url: calendar_event_path(object),
      calendar_event_participants_url: calendar_event_calendar_event_participants_path(object),
      create_calendar_event_participant_url: calendar_event_calendar_event_participants_path(object)
    }
  end

  private

  def start_at
    object.first_start
  end

  def end_at
    full_day ? object.end_date : object.end_datetime
  end

  def format_occurrence(value)
    return if value.blank?

    return value.utc.iso8601 unless full_day

    (value.respond_to?(:utc) ? value.utc.to_date : value.to_date).iso8601
  end
end
