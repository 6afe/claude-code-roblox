# Studio test checklist (v1.11.0) — ask Mohammed before opening Studio

1. Rojo-sync `examples/scaffold`; Output must show boot steps, no red errors.
2. Play solo: profile loads; check DataStore key is `User_<yourId>` (mock in Studio unless API access on).
3. Test > Player Emulator > Show Preroll Ad: gameplay (starter kit, spawn) starts only after ad ends.
4. Mobile emulator: touch controls show; switch to keyboard/gamepad -> hide (PreferredInput).
5. Spam each remote with wrong types/long strings (use command bar): server drops silently, no errors.
6. Rejoin twice fast: session lock wait/steal works, no data loss.
7. Creator Hub: register RTBF template `User_{UserId}` (beta; may not be enabled).
8. Player Emulator with paid-random restrictions: `LootService.PaidRollsAllowed` returns false.
