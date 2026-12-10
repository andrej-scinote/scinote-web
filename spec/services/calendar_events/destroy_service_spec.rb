# frozen_string_literal: true

require 'rails_helper'

describe CalendarEvents::DestroyService do
  let(:user) { create :user }
  let(:team) { create :team, created_by: user }
  let(:repository) { create :repository, team: team, created_by: user }
  let(:row) { create :repository_row, repository: repository, created_by: user }
  let(:start) { Time.utc(2030, 1, 6, 10, 0) }
  let(:rule) { { frequency: 'WEEKLY' } }
  let!(:series) do
    create :calendar_event, team: team, created_by: user, subject: row,
                            start_datetime: start, end_datetime: start + 1.hour, **rule
  end
  let(:third) { start + 2.weeks }
  let(:window) { [start, start + 10.weeks] }

  def call(scope, event: series, occurrence_start_at: third.iso8601)
    described_class.call(event: event, scope: scope, occurrence_start_at: occurrence_start_at)
  end

  def override_for(occurrence)
    CalendarEvents::UpdateService.call(
      event: series, subjects: [row], scope: 'this', occurrence_start_at: occurrence.iso8601,
      params: ActionController::Parameters.new(name: 'Override').permit!
    )
  end

  describe 'this event' do
    it 'cancels only that occurrence' do
      call('this')

      exception = series.exceptions.sole
      expect(exception).to be_cancelled
      expect(exception.original_start_at).to eq third
      expect(series.occurrences_between(*window)).not_to include(third)
      expect(series.occurrences_between(*window).size).to eq 10
      expect(CalendarEvent.active).to contain_exactly(series)
    end

    it 'cancels an override without bringing back the original occurrence' do
      override = override_for(third)

      call('this', event: override, occurrence_start_at: nil)

      expect(override.reload).to be_cancelled
      expect(series.occurrences_between(*window)).not_to include(third)
    end

    it 'rejects a time that is not an occurrence' do
      expect { call('this', occurrence_start_at: (third + 1.hour).iso8601) }
        .to raise_error(ArgumentError)
    end
  end

  describe 'this and following events' do
    it 'ends the series before the occurrence and drops later exceptions' do
      earlier = override_for(start + 1.week)
      override_for(start + 4.weeks)

      call('following')

      expect(series.reload.occurrences_between(*window)).to eq [start]
      expect(series.exceptions).to contain_exactly(earlier)
    end

    it 'deletes the whole series from the first occurrence' do
      override_for(start + 1.week)

      expect { call('following', occurrence_start_at: start.iso8601) }.to change(CalendarEvent, :count).to(0)
    end

    context 'with a series limited by count' do
      let(:rule) { { frequency: 'CUSTOM', interval: 1, interval_unit: 'WEEKLY', repeat_count: 5 } }

      it 'converts the end to a date' do
        call('following')

        series.reload
        expect(series.repeat_count).to be_nil
        expect(series.repeat_until.to_date).to eq (start + 1.week).to_date
        expect(series).to be_valid
      end
    end
  end

  describe 'all events' do
    it 'deletes the series with its exceptions' do
      override_for(start + 1.week)
      call('this', occurrence_start_at: (start + 2.weeks).iso8601)

      expect { call('all') }.to change(CalendarEvent, :count).to(0)
    end
  end
end
