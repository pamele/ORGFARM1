@IsTest
private class AccountFollowUpServiceTest {
    @TestSetup static void createAuthorizedUser() {
        User actor = new User(
            Alias = 'fuAuth', LastName = 'Follow Up Test',
            Email = 'followup@example.invalid',
            Username = 'followup.' + UserInfo.getOrganizationId() + '.' + DateTime.now().getTime() + '@example.invalid',
            ProfileId = UserInfo.getProfileId(),
            EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'en_US', TimeZoneSidKey = 'America/Los_Angeles'
        );
        insert actor;
        insert new PermissionSetAssignment(
            AssigneeId = actor.Id,
            PermissionSetId = [SELECT Id FROM PermissionSet
                               WHERE Name = 'Account_Follow_Up_Automation' LIMIT 1].Id
        );
        grantDateFieldAccess(actor);
    }

    private static void grantDateFieldAccess(User actor) {
        // Field access is separate from permission to activate the High transition.
        insert new PermissionSetAssignment(
            AssigneeId = actor.Id,
            PermissionSetId = [SELECT Id FROM PermissionSet
                               WHERE Name = 'Account_Follow_Up' LIMIT 1].Id
        );
    }

    private static User authorizedUser() {
        return [SELECT Id, UserType FROM User WHERE Alias = 'fuAuth' LIMIT 1];
    }

    private static Account account(String name, String priority) {
        return new Account(Name = name, CustomerPriority__c = priority,
                           NextFollowUpDate__c = Date.today().addDays(7),
                           OwnerId = UserInfo.getUserId());
    }

    @IsTest static void transitionsAndReentry() {
        System.runAs(authorizedUser()) {
        System.assertEquals('Standard', UserInfo.getUserType());
        System.assert(FeatureManagement.checkPermission('Activate_Account_Follow_Up'));
        List<Account> accounts = new List<Account>{
            account('Blank', null), account('Medium', 'Medium'),
            account('Low', 'Low'), account('Already high', 'High')
        };
        insert accounts;
        System.assertEquals(0, [SELECT count() FROM Task WHERE WhatId IN :accounts]);

        for (Account a : accounts) a.CustomerPriority__c = 'High';
        update accounts;
        Map<Id, Task> generated = new Map<Id, Task>();
        for (Task t : [SELECT WhatId, OwnerId, ActivityDate, IsClosed, Subject FROM Task
                       WHERE WhatId IN :accounts]) generated.put(t.WhatId, t);
        System.assertEquals(3, generated.size());
        for (Integer i = 0; i < 3; i++) {
            Task t = generated.get(accounts[i].Id);
            System.assertNotEquals(null, t);
            System.assertEquals(accounts[i].OwnerId, t.OwnerId);
            System.assertEquals(Date.today().addDays(3), t.ActivityDate);
            System.assertEquals(false, t.IsClosed);
            System.assertEquals('Seguimiento de cuenta de prioridad alta', t.Subject);
        }
        update accounts; // High -> High cannot generate another task.
        System.assertEquals(3, [SELECT count() FROM Task WHERE WhatId IN :accounts]);

        List<TaskStatus> closedStatuses = [SELECT ApiName FROM TaskStatus WHERE IsClosed = true LIMIT 1];
        System.assert(!closedStatuses.isEmpty(), 'The development org must support a closed Task status.');
        Task closedTask = generated.get(accounts[0].Id);
        update new Task(Id = closedTask.Id, Status = closedStatuses[0].ApiName);
        accounts[0].Name = 'Blank edited';
        update accounts[0]; // High remains High even when the previous task closes.
        System.assertEquals(3, [SELECT count() FROM Task WHERE WhatId IN :accounts]);
        accounts[3].CustomerPriority__c = 'Low';
        update accounts[3];
        System.assertEquals(3, [SELECT count() FROM Task WHERE WhatId IN :accounts]);
        for (Account saved : [SELECT CustomerPriority__c, NextFollowUpDate__c FROM Account
                              WHERE Id IN :accounts]) {
            System.assertEquals(Date.today().addDays(7), saved.NextFollowUpDate__c);
        }
        }
    }

    @IsTest static void mixedTwoHundredAccountsBoundedLimits() {
        System.runAs(authorizedUser()) {
        List<Account> accounts = new List<Account>();
        for (Integer i = 0; i < 200; i++) {
            accounts.add(account('Bulk ' + i, i >= 150 ? 'High' : 'Medium'));
        }
        insert accounts;
        List<TaskStatus> openDefaults = [SELECT ApiName, MasterLabel FROM TaskStatus
                                         WHERE IsDefault = true AND IsClosed = false LIMIT 1];
        List<TaskStatus> closedStatuses = [SELECT ApiName FROM TaskStatus WHERE IsClosed = true LIMIT 1];
        System.assert(!openDefaults.isEmpty(), 'An open default Task status is required.');
        System.assert(!closedStatuses.isEmpty(), 'A closed Task status is required.');
        List<Task> existing = new List<Task>();
        for (Integer i = 50; i < 125; i++) {
            existing.add(new Task(WhatId = accounts[i].Id, OwnerId = accounts[i].OwnerId,
                Subject = 'Existing', Status = i < 100 ? openDefaults[0].ApiName : closedStatuses[0].ApiName));
        }
        // Several open Tasks on the same Account still yield a single grouped row.
        existing.add(new Task(WhatId = accounts[50].Id, OwnerId = accounts[50].OwnerId,
            Subject = 'Another existing', Status = openDefaults[0].ApiName));
        insert existing;
        for (Integer i = 0; i < 150; i++) {
            if (i < 125) accounts[i].CustomerPriority__c = 'High';
            else accounts[i].CustomerPriority__c = 'Low';
        }

        Test.startTest();
        Integer queriesBefore = Limits.getQueries();
        Integer dmlBefore = Limits.getDmlStatements();
        update accounts;
        System.assert(Limits.getQueries() - queriesBefore <= 2, 'One Task and one TaskStatus query maximum.');
        System.assertEquals(2, Limits.getDmlStatements() - dmlBefore, 'One Account update and one Task insert.');
        Test.stopTest();

        Map<Id, Integer> counts = new Map<Id, Integer>();
        for (Task t : [SELECT WhatId, Status, Subject FROM Task WHERE WhatId IN :accounts]) {
            counts.put(t.WhatId, (counts.containsKey(t.WhatId) ? counts.get(t.WhatId) : 0) + 1);
            if (t.Subject == 'Seguimiento de cuenta de prioridad alta') {
                System.assertEquals(openDefaults[0].ApiName, t.Status);
                if (openDefaults[0].ApiName != openDefaults[0].MasterLabel) {
                    System.assertNotEquals(openDefaults[0].MasterLabel, t.Status,
                        'The stored status must use the API value, not the label.');
                }
            }
        }
        for (Integer i = 0; i < 200; i++) {
            Integer expected = i == 50 ? 2 : i < 100 ? 1 : i < 125 ? 2 : 0;
            System.assertEquals(expected, counts.containsKey(accounts[i].Id) ? counts.get(accounts[i].Id) : 0,
                                'Task count for ' + i);
        }
        for (Account saved : [SELECT Name, CustomerPriority__c, NextFollowUpDate__c FROM Account WHERE Id IN :accounts]) {
            System.assertEquals(Date.today().addDays(7), saved.NextFollowUpDate__c);
            System.assert(saved.Name.startsWith('Bulk '));
            Integer index = Integer.valueOf(saved.Name.substring(5));
            System.assertEquals(index >= 125 && index < 150 ? 'Low' : 'High', saved.CustomerPriority__c);
        }
        }
    }

    @IsTest static void failedTaskInsertDoesNotSaveHighWithoutFollowUp() {
        System.runAs(authorizedUser()) {
        List<Account> accounts = new List<Account>{ account('First', 'Low'), account('Second', 'Medium') };
        insert accounts;
        for (Account a : accounts) a.CustomerPriority__c = 'High';
        // Only the first Task is invalid. Partial Account DML may retry the other row.
        AccountFollowUpService.invalidSubjectAccountIdForTest = accounts[0].Id;
        Database.SaveResult[] results;
        try {
            results = Database.update(accounts, false);
        } finally {
            AccountFollowUpService.invalidSubjectAccountIdForTest = null;
        }
        System.assertEquals(2, results.size());
        System.assertEquals(false, results[0].isSuccess(), 'The Account requiring the invalid Task must fail.');
        Map<Id, Account> savedAccounts = new Map<Id, Account>([
            SELECT CustomerPriority__c, NextFollowUpDate__c FROM Account WHERE Id IN :accounts
        ]);
        Map<Id, Integer> taskCounts = new Map<Id, Integer>();
        for (Task t : [SELECT WhatId FROM Task WHERE WhatId IN :accounts]) {
            taskCounts.put(t.WhatId, (taskCounts.containsKey(t.WhatId) ? taskCounts.get(t.WhatId) : 0) + 1);
        }
        for (Integer i = 0; i < accounts.size(); i++) {
            Account saved = savedAccounts.get(accounts[i].Id);
            System.assertEquals(results[i].isSuccess() ? 'High' : (i == 0 ? 'Low' : 'Medium'),
                saved.CustomerPriority__c, 'Priority must reflect the actual SaveResult.');
            System.assertEquals(Date.today().addDays(7), saved.NextFollowUpDate__c);
            System.assertEquals(results[i].isSuccess() ? 1 : 0,
                taskCounts.containsKey(accounts[i].Id) ? taskCounts.get(accounts[i].Id) : 0,
                'No successful High update may lack its Task; failed updates leave no Task.');
        }
        }
    }

    @IsTest static void deniedStandardCannotActivateButCanMaintainHigh() {
        User unassigned = new User(
            Alias = 'fuDeny', LastName = 'Unassigned', Email = 'unassigned@example.invalid',
            Username = 'unassigned.' + UserInfo.getOrganizationId() + '.' + DateTime.now().getTime() + '@example.invalid',
            ProfileId = UserInfo.getProfileId(), EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US', LocaleSidKey = 'en_US',
            TimeZoneSidKey = 'America/Los_Angeles'
        );
        insert unassigned;
        grantDateFieldAccess(unassigned);
        System.runAs(unassigned) {
            System.assertEquals('Standard', UserInfo.getUserType());
            System.assertEquals(false, FeatureManagement.checkPermission('Activate_Account_Follow_Up'));
            List<Account> accounts = new List<Account>{ account('Denied', 'Medium'), account('Existing high', 'High') };
            insert accounts;
            accounts[0].CustomerPriority__c = 'High';
            accounts[1].Name = 'Edited existing high';
            Integer queriesBefore = Limits.getQueries();
            Database.SaveResult[] results = Database.update(accounts, false);
            // Only the non-High -> High row is blocked, before any Task lookup.
            System.assertEquals(0, Limits.getQueries() - queriesBefore);
            System.assertEquals(false, results[0].isSuccess());
            System.assertEquals(true, results[1].isSuccess());
            String errorText = results[0].getErrors()[0].getMessage();
            System.assertEquals('No se puede activar el seguimiento de esta cuenta.', errorText);
            System.assertEquals(new List<String>{'CustomerPriority__c'}, results[0].getErrors()[0].getFields());
            System.assertEquals(0, [SELECT count() FROM Task WHERE WhatId IN :accounts]);
            Map<Id, Account> saved = new Map<Id, Account>([
                SELECT Name, CustomerPriority__c FROM Account WHERE Id IN :accounts
            ]);
            System.assertEquals('Medium', saved.get(accounts[0].Id).CustomerPriority__c);
            System.assertEquals('High', saved.get(accounts[1].Id).CustomerPriority__c);
            System.assertEquals('Edited existing high', saved.get(accounts[1].Id).Name);

            // Single-record DML uses the same safe field-level error.
            Database.SaveResult single = Database.update(accounts[0], false);
            System.assertEquals(false, single.isSuccess());
            System.assertEquals(errorText, single.getErrors()[0].getMessage());
            Id deniedId = accounts[0].Id;
            System.assertEquals(0, [SELECT count() FROM Task WHERE WhatId = :deniedId]);
        }
    }

    @IsTest static void deniedBulkNeverLooksUpOrCreatesTasks() {
        User actor = new User(
            Alias = 'fuBulk', LastName = 'Unassigned Bulk', Email = 'bulk@example.invalid',
            Username = 'bulk.' + UserInfo.getOrganizationId() + '.' + DateTime.now().getTime() + '@example.invalid',
            ProfileId = UserInfo.getProfileId(), EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US', LocaleSidKey = 'en_US',
            TimeZoneSidKey = 'America/Los_Angeles'
        );
        insert actor;
        grantDateFieldAccess(actor);
        System.runAs(actor) {
            List<Account> accounts = new List<Account>();
            for (Integer i = 0; i < 200; i++) accounts.add(account('Denied bulk ' + i, 'Low'));
            insert accounts;
            for (Account a : accounts) a.CustomerPriority__c = 'High';
            Test.startTest();
            Integer queriesBefore = Limits.getQueries();
            Database.SaveResult[] results = Database.update(accounts, false);
            System.assertEquals(0, Limits.getQueries() - queriesBefore,
                'The denied batch must never query Tasks or TaskStatus.');
            Test.stopTest();
            for (Database.SaveResult result : results) {
                System.assertEquals(false, result.isSuccess());
                System.assertEquals('No se puede activar el seguimiento de esta cuenta.',
                    result.getErrors()[0].getMessage());
            }
            System.assertEquals(0, [SELECT count() FROM Task WHERE WhatId IN :accounts]);
            for (Account saved : [SELECT CustomerPriority__c FROM Account WHERE Id IN :accounts]) {
                System.assertEquals('Low', saved.CustomerPriority__c);
            }
        }
    }

    @IsTest static void externalTypeIsDeniedEvenWithPermission() {
        for (String userType : new List<String>{'CustomerPortal', 'PowerPartner', 'Guest', 'Unknown', null}) {
            System.assertEquals(false, AccountFollowUpService.canActivate(userType, true),
                userType == null ? 'null UserType' : userType);
        }
        System.assertEquals(false, AccountFollowUpService.canActivate('Standard', false));
        System.assertEquals(true, AccountFollowUpService.canActivate('Standard', true));
        // UserType is supplied by the platform in production, not a test override.
    }
}