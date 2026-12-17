import { flushPromises, mount } from '@vue/test-utils';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import HistorySync from '../facebook/HistorySync.vue';
import inboxesAPI from 'dashboard/api/inboxes';
import { useAlert } from 'dashboard/composables';

vi.mock('vue-i18n', () => ({
  useI18n: () => ({
    t: (key, params) => (params ? `${key} ${JSON.stringify(params)}` : key),
  }),
}));
vi.mock('dashboard/composables', () => ({ useAlert: vi.fn() }));
const push = vi.fn();
const updateUISettings = vi.fn();
vi.mock('vue-router', () => ({ useRouter: () => ({ push }) }));
vi.mock('dashboard/composables/useUISettings', () => ({
  useUISettings: () => ({
    uiSettings: {
      value: { conversations_filter_by: { order_by: 'created_at' } },
    },
    updateUISettings,
  }),
}));
vi.mock('dashboard/api/inboxes', () => ({
  default: { getHistorySync: vi.fn(), startHistorySync: vi.fn() },
}));

const syncState = overrides => ({
  status: 'importing',
  progress_percent: 25,
  total_conversations: 40,
  processed_conversations: 10,
  failed_conversations: 0,
  imported_messages: 123,
  error_message: null,
  ...overrides,
});

const ButtonStub = {
  props: ['label', 'isLoading'],
  emits: ['click'],
  template: '<button @click="$emit(\'click\')">{{ label }}</button>',
};

const mountComponent = () =>
  mount(HistorySync, {
    props: { inboxId: 3 },
    global: { stubs: { Button: ButtonStub } },
  });

const progressBar = wrapper =>
  wrapper.find('[data-testid="history-sync-progress"]');

describe('Facebook HistorySync', () => {
  beforeEach(() => {
    vi.useFakeTimers();
    vi.clearAllMocks();
  });

  afterEach(() => {
    vi.useRealTimers();
  });

  it('offers to start when the history was never copied', async () => {
    inboxesAPI.getHistorySync.mockResolvedValue({
      data: syncState({ status: 'not_started', progress_percent: null }),
    });
    const wrapper = mountComponent();
    await flushPromises();

    expect(wrapper.text()).toContain('INBOX_MGMT.HISTORY_SYNC.NOT_STARTED');
    expect(wrapper.text()).toContain('INBOX_MGMT.HISTORY_SYNC.START');
    expect(progressBar(wrapper).exists()).toBe(false);
  });

  it('shows the percentage while importing and keeps polling', async () => {
    inboxesAPI.getHistorySync.mockResolvedValue({ data: syncState() });
    const wrapper = mountComponent();
    await flushPromises();

    expect(progressBar(wrapper).attributes('value')).toBe('25');
    expect(
      wrapper.find('[data-testid="history-sync-status"]').text()
    ).toContain('"percent":25');
    expect(wrapper.find('[data-testid="history-sync-action"]').exists()).toBe(
      false
    );

    inboxesAPI.getHistorySync.mockResolvedValue({
      data: syncState({ progress_percent: 50, processed_conversations: 20 }),
    });
    await vi.advanceTimersByTimeAsync(5000);

    expect(inboxesAPI.getHistorySync).toHaveBeenCalledTimes(2);
    expect(progressBar(wrapper).attributes('value')).toBe('50');
  });

  it('shows an unfilled bar while Meta conversations are still being counted', async () => {
    inboxesAPI.getHistorySync.mockResolvedValue({
      data: syncState({
        status: 'counting',
        progress_percent: null,
        total_conversations: 17,
      }),
    });
    const wrapper = mountComponent();
    await flushPromises();

    expect(progressBar(wrapper).attributes('value')).toBeUndefined();
    expect(wrapper.text()).toContain('INBOX_MGMT.HISTORY_SYNC.COUNTING');
  });

  it('stops polling once the copy is completed and offers to copy again', async () => {
    inboxesAPI.getHistorySync.mockResolvedValue({
      data: syncState({ status: 'completed', progress_percent: 100 }),
    });
    const wrapper = mountComponent();
    await flushPromises();
    await vi.advanceTimersByTimeAsync(30000);

    expect(inboxesAPI.getHistorySync).toHaveBeenCalledTimes(1);
    expect(progressBar(wrapper).attributes('value')).toBe('100');
    expect(wrapper.text()).toContain('INBOX_MGMT.HISTORY_SYNC.RESTART');
  });

  it('shows the failure reason and a retry button', async () => {
    inboxesAPI.getHistorySync.mockResolvedValue({
      data: syncState({
        status: 'failed',
        error_message: 'Facebook authorization expired.',
      }),
    });
    const wrapper = mountComponent();
    await flushPromises();

    expect(wrapper.find('[data-testid="history-sync-status"]').text()).toBe(
      'Facebook authorization expired.'
    );
    expect(wrapper.text()).toContain('INBOX_MGMT.HISTORY_SYNC.RETRY');
  });

  it('starts the copy from the button, then reads the new state', async () => {
    inboxesAPI.getHistorySync.mockResolvedValue({
      data: syncState({ status: 'not_started', progress_percent: null }),
    });
    inboxesAPI.startHistorySync.mockResolvedValue({
      data: syncState({
        status: 'queued',
        progress_percent: null,
        total_conversations: null,
      }),
    });
    const wrapper = mountComponent();
    await flushPromises();

    await wrapper.find('[data-testid="history-sync-action"]').trigger('click');
    await flushPromises();

    expect(inboxesAPI.startHistorySync).toHaveBeenCalledWith(3);
    expect(inboxesAPI.getHistorySync).toHaveBeenCalledTimes(2);
  });

  it('alerts when the copy cannot be started', async () => {
    inboxesAPI.getHistorySync.mockResolvedValue({
      data: syncState({ status: 'failed', error_message: 'x' }),
    });
    inboxesAPI.startHistorySync.mockRejectedValue(new Error('boom'));
    const wrapper = mountComponent();
    await flushPromises();

    await wrapper.find('[data-testid="history-sync-action"]').trigger('click');
    await flushPromises();

    expect(useAlert).toHaveBeenCalledWith(
      'INBOX_MGMT.HISTORY_SYNC.START_ERROR'
    );
  });

  it('opens the inbox on the resolved tab, where the copied conversations are', async () => {
    inboxesAPI.getHistorySync.mockResolvedValue({
      data: syncState({ status: 'completed', progress_percent: 100 }),
    });
    const wrapper = mountComponent();
    await flushPromises();

    await wrapper.find('[data-testid="history-sync-view"]').trigger('click');

    expect(updateUISettings).toHaveBeenCalledWith({
      conversations_filter_by: { order_by: 'created_at', status: 'resolved' },
    });
    expect(push).toHaveBeenCalledWith({
      name: 'inbox_dashboard',
      params: { inbox_id: 3 },
      query: { assignee: 'all' },
    });
  });

  it('has nothing to view before any conversation was copied', async () => {
    inboxesAPI.getHistorySync.mockResolvedValue({
      data: syncState({
        status: 'not_started',
        progress_percent: null,
        processed_conversations: 0,
      }),
    });
    const wrapper = mountComponent();
    await flushPromises();

    expect(wrapper.find('[data-testid="history-sync-view"]').exists()).toBe(
      false
    );
  });

  it('does not poll after it is removed from the page', async () => {
    inboxesAPI.getHistorySync.mockResolvedValue({ data: syncState() });
    const wrapper = mountComponent();
    await flushPromises();
    wrapper.unmount();
    await vi.advanceTimersByTimeAsync(30000);

    expect(inboxesAPI.getHistorySync).toHaveBeenCalledTimes(1);
  });
});
