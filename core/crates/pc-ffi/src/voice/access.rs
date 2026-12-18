//! Guild voice permissions come from one account projection, including channel overwrites.
use super::{State, VoiceCoordinator, command};
use pc_account::{AccountState, permissions::VIEW_CHANNEL};
use pc_model::locks::LockRecover;
use std::sync::Arc;
use tokio::sync::mpsc::{Sender, error::TrySendError};

const STREAM: u64 = 1 << 9;
const CONNECT: u64 = 1 << 20;
const SPEAK: u64 = 1 << 21;
const USE_VAD: u64 = 1 << 25;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, uniffi::Enum)]
pub enum VoiceAccess {
    Unknown,
    Denied,
    ListenOnly,
    PushToTalk,
    #[default]
    Allowed,
}

pub(super) struct VoicePermissions {
    pub(super) audio: VoiceAccess,
    pub(super) video: bool,
    pub(super) stage: bool,
}

impl VoicePermissions {
    pub(super) fn resolve(
        account: &AccountState,
        guild: Option<u64>,
        channel: u64,
        user: u64,
    ) -> Self {
        let Some(guild) = guild else {
            return Self {
                audio: VoiceAccess::Allowed,
                video: true,
                stage: false,
            };
        };
        let (guild, channel, user) = (guild.to_string(), channel.to_string(), user.to_string());
        account.with_snapshot(|snapshot| {
            if snapshot.current_user_id.as_deref() != Some(&user) {
                return Self {
                    audio: VoiceAccess::Unknown,
                    video: false,
                    stage: false,
                };
            }
            let Some(bits) = snapshot.permission_bits(&guild, &channel, &user) else {
                return Self {
                    audio: VoiceAccess::Unknown,
                    video: false,
                    stage: false,
                };
            };
            if bits & VIEW_CHANNEL == 0 || bits & CONNECT == 0 {
                return Self {
                    audio: VoiceAccess::Denied,
                    video: false,
                    stage: false,
                };
            }
            let kind = snapshot
                .guild_channels
                .get(&guild)
                .and_then(|channels| channels.get(&channel))
                .and_then(|channel| channel.kind);
            let audio = match kind {
                // A Stage uses the speaker invitation and suppression state.
                Some(13) => VoiceAccess::Allowed,
                Some(2) if bits & SPEAK == 0 => VoiceAccess::ListenOnly,
                Some(2) if bits & USE_VAD == 0 => VoiceAccess::PushToTalk,
                Some(2) => VoiceAccess::Allowed,
                _ => VoiceAccess::Unknown,
            };
            Self {
                audio,
                video: audio.can_join() && bits & STREAM != 0,
                stage: kind == Some(13),
            }
        })
    }
}

impl VoiceAccess {
    pub(super) fn can_join(self) -> bool {
        !matches!(self, Self::Unknown | Self::Denied)
    }

    // Privileges may narrow during a leg. Only a new user-initiated join can
    // expand them again, even if an overwrite changes during a permission prompt.
    pub(super) fn restricted_by(self, limit: Self) -> Self {
        use VoiceAccess::*;
        match (self, limit) {
            (Denied, _) | (_, Denied) => Denied,
            (Unknown, _) | (_, Unknown) => Unknown,
            (ListenOnly, _) | (_, ListenOnly) => ListenOnly,
            (PushToTalk, _) | (_, PushToTalk) => PushToTalk,
            (Allowed, Allowed) => Allowed,
        }
    }
}

impl State {
    // Capture requests may outlive a permission prompt or a temporary loss of
    // the speaker role. A grant is valid only within one generation and epoch.
    pub(super) fn video_grant(&self) -> Option<u64> {
        (self.target.is_some()
            && self.video_permitted
            && !self.server_audio.suppressed
            && !self.server_audio.request_pending)
            .then_some(self.video_epoch)
    }

    pub(super) fn announced_mute(&self) -> bool {
        self.muted || self.access == VoiceAccess::ListenOnly
    }
}

impl VoiceCoordinator {
    pub(super) fn revoke_video_locked(self: &Arc<Self>, s: &mut State) {
        s.video_epoch = s.video_epoch.wrapping_add(1);
        if let Some(runtime) = &s.runtime {
            runtime.set_camera(false);
        }
        let announced = s.camera_announced == Some(true) || s.streaming || s.screen.advertised();
        s.streaming = false;
        if s.camera_announced == Some(true) {
            s.camera_announced = Some(false);
        }
        self.stop_screen_locked(s, true, None);
        if announced {
            s.controls_pending = true;
            if let Some(commands) = s
                .video_commands
                .as_ref()
                .and_then(|sender| sender.upgrade())
                && !Self::try_flush_controls_locked(s, &commands)
            {
                self.schedule_controls_sync(s, commands);
            }
        }
    }

    pub(crate) fn permissions_changed(
        self: &Arc<Self>,
        account: &AccountState,
        commands: &Sender<Vec<pc_gateway::VoiceCommand>>,
        kind: &str,
    ) {
        if !matches!(
            kind,
            "GUILD_CREATE"
                | "GUILD_UPDATE"
                | "GUILD_DELETE"
                | "GUILD_ROLE_CREATE"
                | "GUILD_ROLE_UPDATE"
                | "GUILD_ROLE_DELETE"
                | "GUILD_MEMBER_ADD"
                | "GUILD_MEMBER_REMOVE"
                | "GUILD_MEMBER_UPDATE"
                | "GUILD_MEMBERS_CHUNK"
                | "GUILD_MEMBER_LIST_UPDATE"
                | "CHANNEL_CREATE"
                | "CHANNEL_UPDATE"
                | "CHANNEL_DELETE"
        ) {
            return;
        }
        let mut s = self.state.lock_recover();
        let Some((Some(guild), channel, user)) = s.target else {
            return;
        };
        let permissions = VoicePermissions::resolve(account, Some(guild), channel, user);
        let access = s.access.restricted_by(permissions.audio);
        if !access.can_join() {
            let mut leave: Vec<_> = s.screen.stops().collect();
            leave.push(command(Some(guild), None, true, s.deafened, false));
            Self::clear(&mut s);
            s.access = access;
            // Do not wait on a full queue with a live local media session. A
            // replacement call cancels the waiter before it can send a late leave.
            if let Err(TrySendError::Full(leave)) = commands.try_send(leave) {
                let owner = Arc::downgrade(self);
                let commands = commands.clone();
                let generation = s.generation;
                s.task = Some(crate::rt().spawn(async move {
                    if let Ok(permit) = commands.reserve().await
                        && let Some(owner) = owner.upgrade()
                    {
                        let s = owner.state.lock_recover();
                        if s.generation == generation {
                            permit.send(leave);
                        }
                    }
                }));
            }
            return;
        }
        let audio_changed = s.access != access;
        s.access = access;
        let had_video = s.video_grant().is_some();
        s.video_permitted = permissions.video;
        let lost_video = had_video && s.video_grant().is_none();
        if audio_changed {
            // Drop queued VAD samples at the transition, before Swift's next poll.
            if let Some(runtime) = &mut s.runtime {
                runtime.mute(true);
            }
            let deafened = s.output_blocked();
            Self::apply_audio_gates_locked(&mut s, deafened);
            if access == VoiceAccess::ListenOnly {
                s.controls_pending = true;
            }
        }
        if lost_video {
            self.revoke_video_locked(&mut s);
        }
        if audio_changed && !Self::try_flush_controls_locked(&mut s, commands) {
            self.schedule_controls_sync(&mut s, commands.clone());
        }
    }

    /// Re-evaluates audio/video restrictions after a moderator moves the active call
    /// to another guild channel. Never disconnects on missing `CONNECT` because the
    /// server itself placed the user in the destination channel.
    pub(crate) fn recheck_moved_channel(
        self: &Arc<Self>,
        account: &AccountState,
        commands: &Sender<Vec<pc_gateway::VoiceCommand>>,
    ) {
        let mut s = self.state.lock_recover();
        let Some((Some(guild), channel, user)) = s.target else {
            return;
        };
        let permissions = VoicePermissions::resolve(account, Some(guild), channel, user);
        if !permissions.audio.can_join() {
            return;
        }
        let access = s.access.restricted_by(permissions.audio);
        let audio_changed = s.access != access;
        s.access = access;
        let had_video = s.video_grant().is_some();
        s.video_permitted = s.video_permitted && permissions.video;
        if permissions.stage {
            s.server_audio.suppressed = true;
        }
        let lost_video = had_video && s.video_grant().is_none();
        if audio_changed || permissions.stage {
            let deafened = s.output_blocked();
            Self::apply_audio_gates_locked(&mut s, deafened);
            if access == VoiceAccess::ListenOnly {
                s.controls_pending = true;
            }
        }
        if lost_video {
            self.revoke_video_locked(&mut s);
        }
        if audio_changed && !Self::try_flush_controls_locked(&mut s, commands) {
            self.schedule_controls_sync(&mut s, commands.clone());
        }
    }
}
#[cfg(test)]
pub(super) mod tests {
    use super::*;
    use crate::{CoreError, PaneClient, voice::tests::client_with_session};
    use serde_json::json;

    fn dispatch(client: &PaneClient, event: &str, data: serde_json::Value) {
        client.account.apply_dispatch(event, data).unwrap();
        let commands = client
            .lifecycle
            .lock_recover()
            .session
            .as_ref()
            .unwrap()
            .voice_commands
            .clone();
        client
            .voice
            .permissions_changed(&client.account, &commands, event);
    }

    pub(in crate::voice) fn deny(client: &PaneClient, flags: u64) {
        dispatch(
            client,
            "CHANNEL_UPDATE",
            json!({
                "guild_id":"1", "id":"2", "permission_overwrites":[
                    {"id":"3","type":1,"allow":"0","deny":flags.to_string()}
                ]
            }),
        );
    }

    #[test]
    fn losing_video_permission_does_not_end_the_voice_leg() {
        let (client, mut commands) = client_with_session();
        client.join_voice(1, 2).unwrap();
        commands.try_recv().unwrap();
        let generation = client.voice_snapshot().generation;
        assert!(client.can_publish_video(generation, 0));
        deny(&client, STREAM);
        assert!(!client.can_publish_video(generation, 0));
        assert!(client.set_self_stream(true).is_err());
        assert!(client.start_voice_screen(generation, None, None).is_err());
        deny(&client, SPEAK);
        assert_eq!(client.voice_snapshot().access, VoiceAccess::ListenOnly);
        assert!(commands.try_recv().unwrap()[0].self_mute);
        assert!(client.can_publish_video(generation, 1));
        assert!(!client.can_publish_video(generation, 0));
        assert!(
            matches!(client.start_voice_screen(generation,None,Some(0)),Err(CoreError::InvalidState{message}) if message=="Video permission unavailable")
        );
        assert!(
            matches!(client.set_voice_camera(generation,0,true),Err(CoreError::InvalidState{message}) if message=="Video permission unavailable")
        );
        assert!(
            matches!(crate::rt().block_on(client.submit_voice_video_frame(generation,0,vec![1])),Err(CoreError::InvalidState{message}) if message=="Video permission unavailable")
        );
        assert!(commands.try_recv().is_err());
        assert_eq!(client.voice_snapshot().channel, Some(2));
    }

    #[test]
    fn permission_revocation_is_immediate_and_recovery_needs_a_new_join() {
        let (client, mut commands) = client_with_session();
        assert_eq!(client.voice_access(1, 2), VoiceAccess::Allowed);
        client.join_voice(1, 2).unwrap();
        commands.try_recv().unwrap();
        let generation = client.voice_snapshot().generation;
        let gate = |ptt| match client.submit_voice_input(generation, vec![1; 1920], ptt) {
            Err(CoreError::InvalidState { message }) => message,
            result => panic!("{result:?}"),
        };
        let blocked = "Voice session is inactive or muted";
        deny(&client, USE_VAD);
        assert_eq!(client.voice_snapshot().access, VoiceAccess::PushToTalk);
        assert_eq!(gate(false), blocked);
        assert_eq!(gate(true), "Voice session is not ready");
        deny(&client, SPEAK);
        assert_eq!(gate(true), blocked);
        assert!(commands.try_recv().unwrap()[0].self_mute);
        client.set_voice_controls(false, false).unwrap();
        assert!(commands.try_recv().unwrap()[0].self_mute);
        deny(&client, 0);
        assert_eq!(client.voice_access(1, 2), VoiceAccess::Allowed);
        assert_eq!(client.voice_snapshot().access, VoiceAccess::ListenOnly);
        assert_eq!(gate(true), blocked);
        deny(&client, CONNECT);
        let stopped = client.voice_snapshot();
        assert!(stopped.channel.is_none());
        assert_ne!(generation, stopped.generation);
        assert_eq!(stopped.access, VoiceAccess::Denied);
        assert!(commands.try_recv().unwrap()[0].channel_id.is_none());
        deny(&client, 0);
        assert!(commands.try_recv().is_err());
        assert!(client.voice_snapshot().channel.is_none());
        client.join_voice(1, 2).unwrap();
        assert!(!commands.try_recv().unwrap()[0].self_mute);
        assert_eq!(client.voice_snapshot().access, VoiceAccess::Allowed);
    }

    #[test]
    fn join_rechecks_permissions_after_preflight_and_keeps_a_listen_only_ceiling() {
        let (client, mut commands) = client_with_session();
        let before = client.voice_access(1, 2);
        deny(&client, VIEW_CHANNEL);
        assert!(client.join_voice_with_access(1, 2, before).is_err());
        assert!(commands.try_recv().is_err());
        deny(&client, SPEAK);
        let listen = client.voice_access(1, 2);
        assert_eq!(listen, VoiceAccess::ListenOnly);
        deny(&client, 0);
        client.join_voice_with_access(1, 2, listen).unwrap();
        assert!(commands.try_recv().unwrap()[0].self_mute);
        let state = client.voice_snapshot();
        assert!(state.server_input_blocked && !state.server_output_blocked && !state.muted);
        dispatch(
            &client,
            "GUILD_MEMBER_REMOVE",
            json!({"guild_id":"1","user":{"id":"3"}}),
        );
        assert_eq!(client.voice_snapshot().access, VoiceAccess::Unknown);
        assert!(client.voice_snapshot().channel.is_none());
    }

    #[test]
    fn stage_speaker_and_dm_are_independent_of_guild_voice_activity_bits() {
        let (client, _commands) = client_with_session();
        dispatch(
            &client,
            "CHANNEL_UPDATE",
            json!({"guild_id":"1","id":"2","type":13}),
        );
        deny(&client, SPEAK | USE_VAD);
        assert_eq!(client.voice_access(1, 2), VoiceAccess::Allowed);
        client.join_voice(0, 7).unwrap();
        deny(&client, CONNECT);
        assert_eq!(client.voice_snapshot().channel, Some(7));
        assert_eq!(client.voice_snapshot().video_grant, Some(0));
        assert_eq!(client.voice_snapshot().access, VoiceAccess::Allowed);
    }

    #[tokio::test]
    async fn video_revocation_closes_local_senders_before_the_queue_drains() {
        let (client, mut commands) = client_with_session();
        client.join_voice(1, 2).unwrap();
        client.set_self_stream(true).unwrap();
        client.voice.state.lock_recover().camera_announced = Some(true);
        let sender = client
            .lifecycle
            .lock_recover()
            .session
            .as_ref()
            .unwrap()
            .voice_commands
            .clone();
        while sender.try_send(Vec::new()).is_ok() {}
        deny(&client, STREAM);
        let state = client.voice_snapshot();
        assert_eq!(state.video_grant, None);
        assert!(state.controls_pending);
        assert_eq!(state.channel, Some(2));
        for _ in 0..sender.max_capacity() {
            commands.recv().await.unwrap();
        }
        let update = tokio::time::timeout(std::time::Duration::from_secs(2), commands.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(update[0].self_video, Some(false));
        assert!(!update[0].self_stream);
        assert!(!update[0].self_mute);
    }

    #[tokio::test]
    async fn revoked_access_clears_the_leg_even_when_leave_has_to_wait() {
        let (client, mut commands) = client_with_session();
        client.join_voice(1, 2).unwrap();
        let sender = client
            .lifecycle
            .lock_recover()
            .session
            .as_ref()
            .unwrap()
            .voice_commands
            .clone();
        while sender.try_send(Vec::new()).is_ok() {}
        deny(&client, VIEW_CHANNEL);
        assert!(client.voice_snapshot().channel.is_none());
        for _ in 0..sender.max_capacity() {
            commands.recv().await.unwrap();
        }
        let leave = tokio::time::timeout(std::time::Duration::from_secs(2), commands.recv())
            .await
            .unwrap()
            .unwrap();
        assert!(leave[0].channel_id.is_none());
    }
}
