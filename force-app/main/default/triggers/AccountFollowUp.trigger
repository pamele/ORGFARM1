trigger AccountFollowUp on Account (before update, after update) {
    if (Trigger.isBefore) {
        AccountFollowUpService.beforeUpdate(Trigger.new, Trigger.oldMap);
    } else {
        AccountFollowUpService.afterUpdate(Trigger.new, Trigger.oldMap);
    }
}