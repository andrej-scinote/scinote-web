# frozen_string_literal: true

class CalendarEvent < ApplicationRecord
  DATE_ATTRIBUTES = %w(start_datetime end_datetime start_date end_date).freeze
  RULE_ATTRIBUTES = %w(frequency interval interval_unit repeat_count repeat_until).freeze
  COPIED_ATTRIBUTES = (%w(name team_id created_by_id event_type event_sub_type description metadata) +
                       DATE_ATTRIBUTES + RULE_ATTRIBUTES).freeze

  belongs_to :team
  belongs_to :created_by, class_name: 'User'
  has_many :calendar_event_participants, inverse_of: :calendar_event, dependent: :destroy
  has_many :users, through: :calendar_event_participants, dependent: :destroy
  has_many :calendar_event_subjects, inverse_of: :calendar_event, dependent: :destroy
  belongs_to :recurring_event, class_name: 'CalendarEvent', optional: true, inverse_of: :exceptions
  has_many :exceptions, class_name: 'CalendarEvent', foreign_key: :recurring_event_id,
                        inverse_of: :recurring_event, dependent: :destroy

  before_save :reset_reminder_sent, if: lambda {
    start_date_changed? || start_datetime_changed? || frequency_changed? || interval_changed? ||
      interval_unit_changed? || repeat_count_changed? || repeat_until_changed?
  }

  validates :description, length: { maximum: Constants::CALENDAR_EVENT_DESCRIPTION_MAX_LENGTH }
  validates :frequency, inclusion: { in: Constants::CALENDAR_EVENT_FREQUENCIES }, allow_nil: true
  validates :interval, numericality: { only_integer: true, greater_than_or_equal_to: 1, less_than_or_equal_to: Constants::CALENDAR_EVENT_MAX_INTERVAL }, if: :custom_frequency?
  validates :interval_unit, inclusion: { in: Constants::CALENDAR_EVENT_INTERVAL_UNITS }, if: :custom_frequency?
  validates :repeat_count, numericality: { only_integer: true, greater_than_or_equal_to: 1,
                                           less_than_or_equal_to: Constants::CALENDAR_EVENT_MAX_REPEAT_COUNT },
                           allow_nil: true, if: :custom_frequency?
  validate :repeat_until_not_before_start, if: -> { custom_frequency? && repeat_until.present? }
  validate :recurrence_fields_consistent
  validate :subjects_present
  validate :custom_validations
  validates :original_start_at, presence: true, if: :recurring_event_id?
  validate :exception_not_recurring, if: :recurring_event_id?

  enum :event_type, { equipment_booking: 0 }

  scope :repository_rows_filter, lambda { |repository_row_ids|
    where(id: CalendarEventSubject.where(subject_type: 'RepositoryRow', subject_id: repository_row_ids).select(:calendar_event_id))
  }
  scope :with_active_repository_rows, -> { where(id: CalendarEventSubject.with_active_repository_row.select(:calendar_event_id)) }
  scope :repository_filter, lambda { |repository_id|
    where(id: CalendarEventSubject.with_active_repository_row
                                  .where(repository_rows: { repository_id: repository_id })
                                  .select(:calendar_event_id))
  }
  scope :datetime_filter, lambda { |start_time, end_time|
    where(
      "(COALESCE(frequency, 'ONCE') = 'ONCE' AND
          ((start_datetime <= :end_time AND end_datetime >= :start_time) OR
           (start_date <= :end_time AND end_date >= :start_time))) OR
       (COALESCE(frequency, 'ONCE') <> 'ONCE' AND
          COALESCE(start_datetime, start_date) <= :end_time AND
          (repeat_until IS NULL OR repeat_until >= :start_time))",
      start_time: start_time, end_time: end_time
    )
  }
  scope :assigned_users_filter, ->(user_ids) { where(id: CalendarEventParticipant.where(user_id: user_ids).select(:calendar_event_id)) }
  scope :active, -> { where(cancelled: false) }
  scope :event_sub_type_filter, ->(sub_types) { where(event_sub_type: sub_types) }

  def subjects
    calendar_event_subjects.map(&:subject)
  end

  def recurring?
    frequency.present? && frequency != 'ONCE'
  end

  def full_day?
    start_date.present? && end_date.present?
  end

  def first_start
    full_day? ? start_date : start_datetime
  end

  def duration
    full_day? ? (end_date - start_date).to_i.days : end_datetime - start_datetime
  end

  # A recurring series, or an exception (override or cancelled occurrence) of one.
  def part_of_series?
    recurring? || recurring_event_id?
  end

  # Normalized start of an occurrence (UTC midnight for full-day events), used to match occurrences and exceptions.
  def occurrence_key(value)
    return if value.blank?

    if full_day?
      date = value.respond_to?(:utc) ? value.utc.to_date : value.to_date
      Time.utc(date.year, date.month, date.day)
    else
      value.to_time.utc.change(usec: 0)
    end
  end

  def find_occurrence(value)
    key = occurrence_key(value)
    return if key.nil?

    window = full_day? ? [key.to_date, key.to_date] : [key - 1.second, key + 1.second]
    occurrences_between(*window, include_excluded: true).find { |occurrence| occurrence_key(occurrence) == key }
  end

  def first_occurrence?(occurrence)
    occurrence_key(first_start) == occurrence_key(occurrence)
  end

  def excluded_occurrence_keys
    return Set.new if new_record?

    starts = exceptions.loaded? ? exceptions.map(&:original_start_at) : exceptions.pluck(:original_start_at)
    starts.compact.to_set { |start| occurrence_key(start) }
  end

  # Start and end of the occurrence with the given key.
  def dates_at(key)
    if full_day?
      { start_date: key.to_date, end_date: key.to_date + duration }
    else
      { start_datetime: key, end_datetime: key + duration }
    end
  end

  # Exception replacing the given occurrence: a one-time copy of the series placed on that occurrence.
  def build_exception(key)
    exception = exceptions.build(attributes.slice(*COPIED_ATTRIBUTES).except(*RULE_ATTRIBUTES))
    exception.assign_attributes(dates_at(key).merge(original_start_at: key, frequency: 'ONCE'))
    exception.user_ids = user_ids
    exception.sync_subjects!(subjects)
    exception
  end

  # Occurrences before the given one, excluded ones included.
  def occurrences_before(key)
    occurrences_between(first_start, full_day? ? key.to_date - 1.day : key - 1.second, include_excluded: true)
  end

  # Ends the series before the given occurrence. The end is always stored as a date on a custom rule,
  # because the edit form shows an end date only for custom rules.
  def truncate_before!(key)
    last = occurrences_before(key).last
    raise ArgumentError, 'Cannot truncate the series before its first occurrence' if last.nil?

    last_date = occurrence_key(last).to_date
    unless custom_frequency?
      self.interval_unit = frequency
      self.interval = 1
      self.frequency = 'CUSTOM'
    end
    self.repeat_count = nil
    self.repeat_until = Time.utc(last_date.year, last_date.month, last_date.day).end_of_day
    save!
  end

  def sync_subjects!(new_subjects)
    if new_record?
      self.calendar_event_subjects = new_subjects.map { |subject| CalendarEventSubject.new(subject: subject) }
      return true
    end

    existing_subjects = calendar_event_subjects.to_a
    added_subjects = new_subjects.reject { |subject| existing_subjects.any? { |event_subject| event_subject.subject == subject } }
    removed_subjects = existing_subjects.reject { |event_subject| new_subjects.include?(event_subject.subject) }

    added_subjects.each { |subject| calendar_event_subjects.create!(subject: subject) }
    removed_subjects.each(&:destroy!)
    calendar_event_subjects.reset

    added_subjects.any? || removed_subjects.any?
  end

  def series_ended?(time)
    return false unless recurring?

    first = first_start
    return false if first.blank?

    if custom_frequency? && repeat_count
      last = first.advance(Constants::CALENDAR_EVENT_INTERVAL_UNITS_STEP.fetch(interval_unit) => [interval.to_i, 1].max * (repeat_count - 1))
      return last.to_time.utc < time.to_time.utc
    end

    repeat_until.present? && repeat_until.to_date < time.to_date
  rescue RangeError, ArgumentError
    true
  end

  def occurrences_between(window_start, window_end, include_excluded: false)
    return [] if window_start.blank? || window_end.blank?

    first = first_start
    return [] if first.blank?

    from = full_day? ? window_start.to_date : window_start.to_time.utc
    to = full_day? ? window_end.to_date : window_end.to_time.utc
    return [] if to < from
    return [first].select { |occurrence| occurrence.between?(from, to) } unless recurring?

    step, count = recurrence_step
    index = if from <= first
              0
            else
              days = (from.to_date - first.to_date).to_i
              months = ((from.year - first.year) * 12) + (from.month - first.month)
              units = { days: days, weeks: days / 7, months: months, years: months / 12 }.fetch(step)

              [(units / count) - 1, 0].max
            end
    result = []

    loop do
      occurrence = first.advance(step => count * index)
      break if occurrence > to || recurrence_ended?(occurrence, index)

      result << occurrence if occurrence >= from
      index += 1
    end

    return result if include_excluded

    excluded = excluded_occurrence_keys
    excluded.empty? ? result : result.reject { |occurrence| excluded.include?(occurrence_key(occurrence)) }
  rescue ArgumentError, TypeError, NoMethodError, KeyError, RangeError
    []
  end

  private

  def recurrence_step
    case frequency
    when 'DAILY' then [:days, 1]
    when 'WEEKLY' then [:weeks, 1]
    when 'MONTHLY' then [:months, 1]
    else [Constants::CALENDAR_EVENT_INTERVAL_UNITS_STEP.fetch(interval_unit), [interval.to_i, 1].max]
    end
  end

  def subjects_present
    errors.add(:calendar_event_subjects, :blank) if calendar_event_subjects.reject(&:marked_for_destruction?).empty?
  end

  def custom_validations
    subjects = calendar_event_subjects.reject(&:marked_for_destruction?).map(&:subject)

    case subjects.first
    when RepositoryRow
      validate_repository_row_subjects(subjects)
    end
  end

  def validate_repository_row_subjects(subjects)
    return if subjects.all? { |subject| subject.is_a?(RepositoryRow) } && subjects.map(&:repository_id).uniq.size == 1

    errors.add(:base, I18n.t('equipment_bookings.errors.multiple_inventories'))
  end

  def exception_not_recurring
    errors.add(:frequency, :invalid) if recurring?
  end

  def recurrence_fields_consistent
    unless custom_frequency?
      %i(interval interval_unit repeat_count).each do |attribute|
        errors.add(attribute, :present) if self[attribute].present?
      end
    end
    errors.add(:repeat_until, :present) if repeat_until.present? && (!recurring? || (custom_frequency? && repeat_count.present?))
  end

  def recurrence_ended?(occurrence, index)
    return true if custom_frequency? && repeat_count && index >= repeat_count

    repeat_until.present? && occurrence.to_date > repeat_until.to_date
  end

  def custom_frequency?
    frequency == 'CUSTOM'
  end

  def repeat_until_not_before_start
    start = start_date || start_datetime
    return if start.blank?

    errors.add(:repeat_until, :invalid) if repeat_until.to_date < start.to_date
  end

  def reset_reminder_sent
    self.reminder_sent = false
    self.last_reminded_occurrence_at = nil
  end
end
