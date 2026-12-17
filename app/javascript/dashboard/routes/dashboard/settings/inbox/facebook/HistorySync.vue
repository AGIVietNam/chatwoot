<script setup>
import { computed, onBeforeUnmount, onMounted, ref } from 'vue';
import { useI18n } from 'vue-i18n';
import { useAlert } from 'dashboard/composables';
import inboxesAPI from 'dashboard/api/inboxes';
import Button from 'dashboard/components-next/button/Button.vue';

const props = defineProps({
  inboxId: { type: Number, required: true },
});

const POLL_INTERVAL_MS = 5000;
const RUNNING_STATUSES = ['queued', 'counting', 'importing'];
// Neon rainbow fill with a soft glow; hue rotation makes every colour travel through the bar.
// Tailwind only generates classes it finds as literal text, so these must not be built at runtime.
const PROGRESS_FILL = [
  '[&::-webkit-progress-value]:rounded-full',
  '[&::-webkit-progress-value]:transition-all',
  '[&::-webkit-progress-value]:duration-500',
  '[&::-webkit-progress-value]:animate-rainbow-shift',
  '[&::-webkit-progress-value]:bg-[linear-gradient(90deg,#ff2d95,#ff7a00,#ffe600,#39ff14,#00f0ff,#3d5afe,#b517ff,#ff2d95)]',
  '[&::-moz-progress-bar]:rounded-full',
  '[&::-moz-progress-bar]:animate-rainbow-shift',
  '[&::-moz-progress-bar]:bg-[linear-gradient(90deg,#ff2d95,#ff7a00,#ffe600,#39ff14,#00f0ff,#3d5afe,#b517ff,#ff2d95)]',
  'shadow-[0_0_8px_1px_rgba(0,240,255,0.45),0_0_16px_2px_rgba(255,45,149,0.25)]',
];

const { t } = useI18n();

const sync = ref(null);
const isStarting = ref(false);
let pollTimer = null;

const status = computed(() => sync.value?.status ?? 'not_started');
const isRunning = computed(() => RUNNING_STATUSES.includes(status.value));
const percent = computed(() => sync.value?.progress_percent ?? null);
const isCounting = computed(() => percent.value === null && isRunning.value);

const counts = computed(() => ({
  processed: sync.value?.processed_conversations ?? 0,
  total: sync.value?.total_conversations ?? 0,
  messages: sync.value?.imported_messages ?? 0,
  skipped: sync.value?.failed_conversations ?? 0,
}));

const statusText = computed(() => {
  if (status.value === 'not_started')
    return t('INBOX_MGMT.HISTORY_SYNC.NOT_STARTED');
  if (isCounting.value)
    return t('INBOX_MGMT.HISTORY_SYNC.COUNTING', counts.value);
  if (status.value === 'importing')
    return t('INBOX_MGMT.HISTORY_SYNC.IMPORTING', {
      percent: percent.value,
      ...counts.value,
    });
  if (status.value === 'completed')
    return t('INBOX_MGMT.HISTORY_SYNC.COMPLETED', counts.value);
  return sync.value?.error_message || t('INBOX_MGMT.HISTORY_SYNC.FAILED');
});

const buttonLabel = computed(() => {
  if (status.value === 'not_started') return t('INBOX_MGMT.HISTORY_SYNC.START');
  return status.value === 'failed'
    ? t('INBOX_MGMT.HISTORY_SYNC.RETRY')
    : t('INBOX_MGMT.HISTORY_SYNC.RESTART');
});

const stopPolling = () => {
  clearTimeout(pollTimer);
  pollTimer = null;
};

const fetchStatus = async () => {
  try {
    const { data } = await inboxesAPI.getHistorySync(props.inboxId);
    sync.value = data;
  } catch (error) {
    // Keep showing the last known state; the next poll tries again.
  }
  stopPolling();
  if (isRunning.value) pollTimer = setTimeout(fetchStatus, POLL_INTERVAL_MS);
};

const startSync = async () => {
  isStarting.value = true;
  try {
    const { data } = await inboxesAPI.startHistorySync(props.inboxId);
    sync.value = data;
    await fetchStatus();
  } catch (error) {
    useAlert(t('INBOX_MGMT.HISTORY_SYNC.START_ERROR'));
  } finally {
    isStarting.value = false;
  }
};

onMounted(fetchStatus);
onBeforeUnmount(stopPolling);
</script>

<template>
  <div
    class="flex flex-col gap-3 p-4 border rounded-xl border-n-weak bg-n-solid-2"
    data-testid="facebook-history-sync"
  >
    <div class="flex items-start justify-between gap-4">
      <div class="flex flex-col gap-1">
        <h3 class="text-sm font-medium text-n-slate-12">
          {{ t('INBOX_MGMT.HISTORY_SYNC.TITLE') }}
        </h3>
        <p class="text-sm text-n-slate-11" data-testid="history-sync-status">
          {{ statusText }}
        </p>
      </div>
      <Button
        v-if="!isRunning && sync"
        :label="buttonLabel"
        :is-loading="isStarting"
        size="sm"
        variant="faded"
        color="slate"
        @click="startSync"
      />
    </div>
    <progress
      v-if="isRunning || status === 'completed'"
      :value="isCounting ? undefined : percent"
      max="100"
      class="block w-full h-2 overflow-hidden border-0 rounded-full appearance-none bg-n-alpha-2 [&::-webkit-progress-bar]:bg-n-alpha-2"
      :class="[PROGRESS_FILL]"
      data-testid="history-sync-progress"
    />
    <p v-if="counts.skipped > 0 && !isRunning" class="text-xs text-n-slate-11">
      {{ t('INBOX_MGMT.HISTORY_SYNC.SKIPPED', counts) }}
    </p>
  </div>
</template>
