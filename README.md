# Add a Function App to a private network with Terraform

### Managed identity, role assignments, VNet integration, variables and outputs

This tutorial picks up where [the Terraform private endpoint lab](https://github.com/W0rmsp17/azlab-05-terraform) left off. That lab rebuilt the network and storage in code; this one adds the rest of the [portal private endpoint lab](https://github.com/W0rmsp17/azlab-04-private-endpoint): a Function App that reaches storage privately and hands out short-lived download links.

By the end you'll have:

- **Variables**, so names and the region are set in one place instead of typed into every resource.
- A **user-assigned managed identity** with exactly two storage roles.
- A **Flex Consumption Function App**, integrated into the VNet, using that identity.
- **Outputs**, so Terraform prints what you need (like the function's address) when it finishes.
- A working download link, fetched over the private endpoint, with storage closed to the internet.

> **Learning by prediction.** At a few points you'll see a *Stop and predict* box. Make a guess before you run the step, then open the answer.

---

## Contents

1. [Starting point](#1-starting-point)
2. [Variables](#2-variables)
3. [Managed identity](#3-managed-identity)
4. [Role assignments](#4-role-assignments)
5. [Function App](#5-function-app)
6. [Outputs](#6-outputs)
7. [Deploy the code and test it](#7-deploy-the-code-and-test-it)
8. [Troubleshooting](#8-troubleshooting)
9. [Clean-up](#9-clean-up)

Before you clean up, [check yourself](#check-yourself) with five exam-style questions.

---

## 1. Starting point

Copy these files from the previous lab into a new folder: `providers.tf`, `main.tf`, `.gitignore` and `.terraform.lock.hcl`. **Don't** copy `terraform.tfstate` or the `.terraform/` folder: this project gets its own fresh state. Run `terraform init`, then `terraform plan`: **8 to add**, the same eight resources as before.

## 2. Variables

Every name in `main.tf` still has the old lab number typed into it. A **variable** sets a value once, and everything uses it, like a function parameter.

Create `variables.tf`:

```hcl
variable "prefix" {
  default = "azlab-06"
}

variable "location" {
  default = "australiasoutheast"
}
```

![variables.tf with prefix and location](images/02-variables.png)

- A variable block has **one label**, its name. There's no type label and no nickname.
- `default` is the value used unless you supply another. Optionally add `type = string` (no quotes: `string` is a keyword), so Terraform rejects a wrong kind of value early.

### Using them

| When the variable is... | Write | Example |
| --- | --- | --- |
| The **whole** value | `var.name`, no quotes, no `$` | `location = var.location` |
| **Part** of a piece of text | `"${var.name}"` inside the quotes | `name = "${var.prefix}-vnet"` |

`var.` is required, the same way a resource pointer needs its type: it tells Terraform *what kind* of thing `prefix` is. The `${ }` is string interpolation, like `$"{prefix}-vnet"` in C#.

Only the resource group needs `var.location`: everything else already points at `azurerm_resource_group.rg.location`, so it follows automatically.

> **Storage account names** can't contain hyphens, so `"${var.prefix}storage"` would give `azlab-06storage`, which Azure rejects.

> **Save before you plan.** Terraform reads the files on disk, not what's open in your editor. An unsaved tab (the dot next to the file name) means `plan` and `apply` use the old version.

## 3. Managed identity

The function needs an identity to sign in to storage with. A **user-assigned** identity is its own resource, so it's built once and the other resources point at it:

```hcl
resource "azurerm_user_assigned_identity" "func" {
  name                = "${var.prefix}-func-uami"
  location            = var.location
  resource_group_name = azurerm_resource_group.rg.name
}
```

There's nothing to choose inside: the resource type already says *user-assigned*. Azure fills in three IDs when it's created, and each gets used somewhere different:

| Attribute | What it is | Used by |
| --- | --- | --- |
| `.id` | The Azure resource ID | The Function App, to attach the identity |
| `.principal_id` | The Entra **object ID** | Role assignments |
| `.client_id` | The Entra **application (client) ID** | The code, through `AZURE_CLIENT_ID` |

## 4. Role assignments

A role assignment is also its own resource, one block per role. It answers the same three questions as the portal: **which role, on what, for whom**.

```hcl
resource "azurerm_role_assignment" "delegator" {
  role_definition_name = "Storage Blob Delegator"
  scope                = azurerm_storage_account.sa.id
  principal_id         = azurerm_user_assigned_identity.func.principal_id
}

resource "azurerm_role_assignment" "reader" {
  role_definition_name = "Storage Blob Data Reader"
  scope                = azurerm_storage_account.sa.id
  principal_id         = azurerm_user_assigned_identity.func.principal_id
}
```

- `role_definition_name` must match the portal's role name exactly.
- `scope` takes the storage account's full `.id`. Don't forget the nickname: `azurerm_storage_account.id` fails, `azurerm_storage_account.sa.id` works.
- `principal_id` takes `.principal_id`, **not** `.id`. Entra grants roles to an object ID, not an Azure resource ID.
- Role assignments can't have tags.

## 5. Function App

In the portal, one wizard creates the Function App. Terraform makes you build the pieces it hid:

1. A **service plan**: where the function runs and how it's billed.
2. A **deployment storage account and container**: Flex Consumption keeps your code package in blob storage.
3. The **Function App**, which points at both.

### The service plan

```hcl
resource "azurerm_service_plan" "plan" {
  name                = "${var.prefix}-plan"
  location            = var.location
  resource_group_name = azurerm_resource_group.rg.name
  os_type             = "Linux"
  sku_name            = "FC1"
}
```

`FC1` is how Terraform spells Flex Consumption, which only runs on Linux.

### Deployment storage

<details>
<summary><strong>Stop and predict:</strong> your data storage account has public access disabled. GitHub Actions uploads your code from outside Azure. Can the function keep its code there?</summary>

No. The upload would be blocked, the same way your laptop was blocked in the portal lab. The function gets a second storage account for its code, with public access left on. The portal created this one for you without asking.

</details>

```hcl
resource "azurerm_storage_account" "blob" {
  name                      = "azlab06funcstorage"
  location                  = var.location
  resource_group_name       = azurerm_resource_group.rg.name
  account_tier              = "Standard"
  account_replication_type  = "LRS"
  shared_access_key_enabled = false
}

resource "azurerm_storage_container" "func" {
  name               = "deploy"
  storage_account_id = azurerm_storage_account.blob.id
}
```

With shared keys off, the function has to use its identity for this account too. It reads its code package from `deploy` every time it starts, and keeps its own runtime data (keys, timers) here, so it needs a third role:

```hcl
resource "azurerm_role_assignment" "deploy" {
  role_definition_name = "Storage Blob Data Owner"
  scope                = azurerm_storage_account.blob.id
  principal_id         = azurerm_user_assigned_identity.func.principal_id
}
```

- This is a new block, not an edit to the others. A role assignment is always **one role, on one scope, for one identity**.
- **Storage Blob Data Owner** is data plane: it reads and writes blobs. Plain **Owner** is control plane: it manages the account's settings but can't read a single blob.
- Roles don't carry across accounts, so the reader role on the data storage is still needed.

### The Function App

```hcl
resource "azurerm_function_app_flex_consumption" "func" {
  name                              = "${var.prefix}-func"
  location                          = var.location
  resource_group_name               = azurerm_resource_group.rg.name
  service_plan_id                   = azurerm_service_plan.plan.id
  storage_container_type            = "blobContainer"
  storage_container_endpoint        = "${azurerm_storage_account.blob.primary_blob_endpoint}${azurerm_storage_container.func.name}"
  storage_authentication_type       = "UserAssignedIdentity"
  storage_user_assigned_identity_id = azurerm_user_assigned_identity.func.id
  runtime_name                      = "python"
  runtime_version                   = "3.14"
  virtual_network_subnet_id         = azurerm_subnet.func.id

  site_config {}

  app_settings = {
    FILES_ACCOUNT_URL = azurerm_storage_account.sa.primary_blob_endpoint
    FILES_CONTAINER   = "files"
    AZURE_CLIENT_ID   = azurerm_user_assigned_identity.func.client_id
  }

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.func.id]
  }
}
```

- **`storage_container_endpoint`** is the container's URL: the account's blob endpoint (which already ends in `/`) with the container name added. Two lookups joined inside one string.
- **`storage_authentication_type`** and **`storage_user_assigned_identity_id`** go together: the first says "use a user-assigned identity", the second says which one.
- **`runtime_version`** is quoted. Unquoted, it's a number, and `3.10` would quietly become `3.1`.
- **`site_config {}`** is required even when empty, like `features {}` in the provider.
- **`identity`** is a nested block. `identity_ids` is a **list**, in square brackets, because an app can have more than one identity.
- **Inside `${ }`** everything is an expression: `"${azlab-06}-func"` is read as *azlab minus 06* and fails. Use `"${var.prefix}-func"`.
- **`virtual_network_subnet_id`** is the portal's outbound VNet integration: the function's traffic to storage leaves through the func subnet, where the private DNS zone sends it to the private endpoint.
- **`app_settings`** is a **map**: an argument with `=` and curly brackets, next to `site_config`, not inside it. Values Terraform creates are looked up, not typed: a pasted client ID goes stale the next time the identity is rebuilt. Only type what you choose yourself, like `"files"`.

### Delegating the subnet

In the portal, plugging the function into a subnet quietly **delegated** it: handed it over to the Functions platform so nothing else can use it. Terraform won't do that for you. Add a nested block **inside the func subnet** (not the Function App):

```hcl
resource "azurerm_subnet" "func" {
  # ...name, resource group, VNet, address_prefixes as before...

  delegation {
    name = "flex"

    service_delegation {
      name    = "Microsoft.App/environments"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}
```

- Flex Consumption runs on the Container Apps platform underneath, which is why the service is `Microsoft.App/environments`.
- `actions` is what Azure fills in anyway. Leave it out and every plan shows a change that never goes away.

> **Name resources by their job.** This lab reused `func` for the identity, a storage account and a container, and `blob` for a storage account and the private endpoint. Terraform allows it (the type keeps them apart), but it makes references easy to mix up. Names like `files`, `deploy` and `func` (identity only) can't be confused.

### Renaming a resource's nickname

Changing a nickname (say `azurerm_storage_account.func` to `.blob`) makes the plan want to **destroy and recreate** the resource. State knows it by the old address, so Terraform thinks one was deleted and a new one added.

A `moved` block tells Terraform it's the same resource under a new address. It goes at the top level of `main.tf`, not inside another block:

![moved block](images/05-moved-block.png)

The plan now shows a move instead of a replace. Moves aren't counted in the `to add / change / destroy` summary, so look for the line above it:

![Plan output showing the storage account has moved](images/05-moved-plan.png)

Once it's applied, the `moved` block can stay as a record or be deleted.

## 6. Outputs

After a build you usually go looking for a few values: the function's name to deploy to, its address to test. An **output** makes Terraform print them at the end of every apply, and lets a pipeline read them later.

Create `outputs.tf`:

```hcl
output "function_name" {
  value = azurerm_function_app_flex_consumption.func.name
}

output "function_hostname" {
  value = azurerm_function_app_flex_consumption.func.default_hostname
}

output "resource_group" {
  value = azurerm_resource_group.rg.name
}
```

An output block has **one label**, its name, and one line: `value`, pointing at what to show. File names are only for you: Terraform reads every `.tf` file in the folder as one.

Outputs aren't Azure resources, so the plan shows no resource changes, only a *Changes to Outputs* section:

![Changes to Outputs listing the three values](images/06-outputs.png)

Run `terraform output` any time to print them again without applying.

## 7. Deploy the code and test it

<!-- TODO -->

---

## 8. Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| `Reference to undeclared resource` | Missing nickname, e.g. `azurerm_storage_account.id` | Use `type.nickname.attribute` |
| `Unsupported block type` | Block name misspelled (e.g. `indentity`) | Check the spelling |
| Plan uses old names after editing | File not saved | Save, then plan again |
| Plan wants to replace a resource you only renamed | Nickname changed | Add a `moved` block |
| `Blocks of type "delegation" are not expected here` | Delegation block put in the Function App | Move it into the func subnet |
| Setting holds text like `azurerm_storage_account.sa...` | Reference wrapped in quotes | Remove the quotes |
| `expected public_network_access to be one of ["Enabled" "Disabled"]` | Wrong capitalisation | Use `"Enabled"` or `"Disabled"` exactly |

## Check yourself

<!-- TODO -->

## 9. Clean-up

<!-- TODO -->

---

### Licence

[MIT](LICENSE)
