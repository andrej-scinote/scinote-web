# frozen_string_literal: true

require 'rails_helper'

describe CalendarEvents::OverlapCheckService do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create :user }
  let(:team) { create :team, created_by: user }
  let(:repository) { create :repository, team: team, created_by: user }
  let(:row) { create :repository_row, repository: repository, created_by: user }
  let(:other_row) { create :repository_row, repository: repository, created_by: user }
  let(:now) { Time.utc(2030, 1, 1, 8, 0) }
  let(:start) { Time.utc(2030, 1, 7, 10, 0) }

  around { |example| travel_to(now) { example.run } }

  def existing_event(subjects: [row], **attributes)
    create :calendar_event, team: team, created_by: user, subjects: subjects,
                            start_datetime: start, end_datetime: start + 1.hour, **attributes
  end

  def ranges(**attributes)
    event = build :calendar_event, team: team, created_by: user, subject: row,
                                   start_datetime: start, end_datetime: start + 1.hour, **attributes
    event.occurrence_ranges_between(now, now + 1.year)
  end

  def call(ranges, subjects: [row], exclude_series_id: nil)
    described_class.call(ranges: ranges, subjects: subjects, exclude_series_id: exclude_series_id)
  end

  it 'returns the item booked at an overlapping time' do
    existing_event(start_datetime: start + 30.minutes, end_datetime: start + 2.hours)

    expect(call(ranges)).to eq [row]
  end

  it 'does not treat back-to-back events as an overlap' do
    existing_event(start_datetime: start + 1.hour, end_datetime: start + 2.hours)
    existing_event(start_datetime: start - 1.hour, end_datetime: start)

    expect(call(ranges)).to be_empty
  end

  it 'ignores events on other items' do
    existing_event(subjects: [other_row])

    expect(call(ranges)).to be_empty
  end

  it 'ignores overlaps in the past' do
    past = now - 2.days
    existing_event(start_datetime: past, end_datetime: past + 1.hour)

    expect(call(ranges(start_datetime: past, end_datetime: past + 1.hour))).to be_empty
  end

  it 'ignores cancelled events' do
    existing_event(cancelled: true)

    expect(call(ranges)).to be_empty
  end

  it 'returns only the items with an overlap' do
    existing_event(subjects: [other_row])
    existing_event(subjects: [row], start_datetime: start + 5.hours, end_datetime: start + 6.hours)

    expect(call(ranges, subjects: [row, other_row])).to eq [other_row]
  end

  it 'treats a full-day event as overlapping anything on that day' do
    existing_event(start_datetime: nil, end_datetime: nil, start_date: start.to_date, end_date: start.to_date)

    expect(call(ranges(start_datetime: start.change(hour: 23), end_datetime: start.change(hour: 23, min: 30))))
      .to eq [row]
    expect(call(ranges(start_datetime: start + 1.day, end_datetime: start + 1.day + 1.hour))).to be_empty
  end

  context 'with recurring events' do
    let!(:weekly) { existing_event(frequency: 'WEEKLY') }

    it 'finds an overlap with a later occurrence of an existing series' do
      later = start + 3.weeks

      expect(call(ranges(start_datetime: later, end_datetime: later + 1.hour))).to eq [row]
    end

    it 'finds an overlap between a new series and an existing series' do
      first = start + 1.day

      expect(call(ranges(start_datetime: first, end_datetime: first + 1.hour, frequency: 'WEEKLY'))).to be_empty
      expect(call(ranges(start_datetime: first, end_datetime: first + 1.hour, frequency: 'DAILY'))).to eq [row]
    end

    it 'ignores occurrences moved away by an override' do
      moved = start + 1.week
      create :calendar_event, team: team, created_by: user, subject: row, recurring_event: weekly,
                              original_start_at: moved, frequency: 'ONCE',
                              start_datetime: moved + 3.hours, end_datetime: moved + 4.hours

      expect(call(ranges(start_datetime: moved, end_datetime: moved + 1.hour))).to be_empty
      expect(call(ranges(start_datetime: moved + 3.hours, end_datetime: moved + 4.hours))).to eq [row]
    end

    it 'excludes the series being edited and its overrides' do
      create :calendar_event, team: team, created_by: user, subject: row, recurring_event: weekly,
                              original_start_at: start + 1.week, frequency: 'ONCE', cancelled: false,
                              start_datetime: start + 1.week, end_datetime: start + 1.week + 1.hour

      expect(call(ranges(frequency: 'WEEKLY'), exclude_series_id: weekly.id)).to be_empty
    end
  end
end
