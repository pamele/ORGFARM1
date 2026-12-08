// System-context automation must see ALL open Tasks, including those the
// updating user cannot see; no queried Task data is returned to the caller.
public without sharing class AccountFollowUpService {
    @TestVisible private static Id invalidSubjectAccountIdForTest;

    // Both conditions are required; permission assignment alone cannot admit
    // an external, guest or unrecognized execution identity.
    @TestVisible private static Boolean canActivate(String userType, Boolean hasPermission) {
        return userType == 'Standard' && hasPermission == true;
    }

    public static void beforeUpdate(List<Account> accounts, Map<Id, Account> oldAccounts) {
        Boolean authorized = canActivate(UserInfo.getUserType(),
            FeatureManagement.checkPermission('Activate_Account_Follow_Up'));
        for (Account account : accounts) {
            if (account.CustomerPriority__c == 'High' &&
                oldAccounts.get(account.Id).CustomerPriority__c != 'High' && !authorized) {
                account.CustomerPriority__c.addError('No se puede activar el seguimiento de esta cuenta.');
            }
        }
    }

    public static void afterUpdate(List<Account> accounts, Map<Id, Account> oldAccounts) {
        Map<Id, Account> transitioning = new Map<Id, Account>();
        for (Account account : accounts) {
            if (account.CustomerPriority__c == 'High' &&
                oldAccounts.get(account.Id).CustomerPriority__c != 'High') {
                transitioning.put(account.Id, account);
            }
        }
        if (transitioning.isEmpty()) return;

        Set<Id> candidateIds = transitioning.keySet();
        Set<Id> alreadyOpen = new Set<Id>();
        for (AggregateResult row : [SELECT WhatId FROM Task
                                    WHERE WhatId IN :candidateIds AND IsClosed = false
                                    GROUP BY WhatId]) {
            alreadyOpen.add((Id) row.get('WhatId'));
        }

        List<Task> followUps = new List<Task>();
        for (Account account : transitioning.values()) {
            if (!alreadyOpen.contains(account.Id)) {
                followUps.add(new Task(
                    WhatId = account.Id,
                    OwnerId = account.OwnerId,
                    Subject = Test.isRunningTest() && account.Id == invalidSubjectAccountIdForTest
                        ? ''.leftPad(256, 'x') : 'Seguimiento de cuenta de prioridad alta',
                    ActivityDate = Date.today().addDays(3)
                ));
            }
        }
        if (followUps.isEmpty()) return;

        // Never rely on an org's Task default silently: a closed/absent default
        // must fail the Account transaction rather than save High without an open Task.
        List<TaskStatus> openDefaults = [SELECT ApiName FROM TaskStatus
                                         WHERE IsDefault = true AND IsClosed = false LIMIT 1];
        if (openDefaults.isEmpty()) {
            throw new TaskStatusUnavailableException('No hay un estado predeterminado abierto para Task.');
        }
        for (Task task : followUps) task.Status = openDefaults[0].ApiName;
        // All-or-none within this trigger attempt. Database.update(..., false)
        // can retry other Account rows; a row without its Task must not commit.
        insert followUps;
    }

    public class TaskStatusUnavailableException extends Exception {}
}