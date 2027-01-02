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
  public_network_access     = "Enabled"
  shared_access_key_enabled = true
}

resource "azurerm_storage_container" "func" {
  name               = "deploy"
  storage_account_id = azurerm_storage_account.blob.id
}
```

This account keeps **shared keys on**, unlike the data storage. The Functions host uses it for its code package and its own runtime data (function keys, timers), and the AzureRM provider currently forces a key-based connection for that: see [the host storage bug](#the-host-storage-bug) below. The data storage, which is what this lab protects, stays key-less and private.

The identity also gets a data role here, ready for when the provider lets the host use it:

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
  storage_authentication_type       = "StorageAccountConnectionString"
  storage_access_key                = azurerm_storage_account.blob.primary_access_key
  runtime_name                      = "python"
  runtime_version                   = "3.14"
  virtual_network_subnet_id         = azurerm_subnet.func.id

  site_config {
    application_insights_connection_string = azurerm_application_insights.ai.connection_string
  }

  app_settings = {
    FILES_ACCOUNT_URL = trimsuffix(azurerm_storage_account.sa.primary_blob_endpoint, "/")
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
- **`storage_authentication_type`** says how the host signs in to its storage. It could be `"UserAssignedIdentity"` (with `storage_user_assigned_identity_id` saying which one), but see the bug below.
- **`trimsuffix(..., "/")`** is a built-in Terraform **function**. `primary_blob_endpoint` ends in `/`, and the code adds another before the container name. A double slash makes storage read an empty container name and reject the link with `InvalidUri`.
- **`runtime_version`** is quoted. Unquoted, it's a number, and `3.10` would quietly become `3.1`.
- **`site_config {}`** is required even when empty, like `features {}` in the provider.
- **`identity`** is a nested block. `identity_ids` is a **list**, in square brackets, because an app can have more than one identity.
- **Inside `${ }`** everything is an expression: `"${azlab-06}-func"` is read as *azlab minus 06* and fails. Use `"${var.prefix}-func"`.
- **`virtual_network_subnet_id`** is the portal's outbound VNet integration: the function's traffic to storage leaves through the func subnet, where the private DNS zone sends it to the private endpoint.
- **`app_settings`** is a **map**: an argument with `=` and curly brackets, next to `site_config`, not inside it. Values Terraform creates are looked up, not typed: a pasted client ID goes stale the next time the identity is rebuilt. Only type what you choose yourself, like `"files"`.

### The host storage bug

The cleanest design is key-less everywhere: `storage_authentication_type = "UserAssignedIdentity"` and `shared_access_key_enabled = false` on the deploy storage. It doesn't work today. The provider always adds an `AzureWebJobsStorage` app setting holding a **key-based connection string**, with an **empty key** when the app is set to use an identity. The host tries the empty key, storage refuses it, and the host never starts ([provider issue #29149](https://github.com/hashicorp/terraform-provider-azurerm/issues/29149)).

Symptoms, in the order you meet them:

1. `func publish` ends with *Deployment was successful but the app appears to be unhealthy*.
2. Fetching function keys (portal or CLI) fails with `BadRequest` / *InternalServerError from host runtime*: keys are stored in host storage.
3. The app's address times out, and Application Insights shows **no telemetry at all**: the host dies before logging starts.

You can check the setting without revealing the key:

```powershell
az functionapp config appsettings list -n azlab-06-func -g azlab-06-terraform --query "[?name=='AzureWebJobsStorage'].value" -o tsv | % { ($_ -split ';' | % { ($_ -split '=')[0] }) -join ', ' }
```

The fix used here: keys **on** for the deploy storage and `StorageAccountConnectionString` auth, so Terraform injects the real key. A fully key-less version is possible with the `azapi` provider, which is a topic for later.

### Application Insights

Without logging, a host that won't start is a black box. The portal creates Application Insights for you; Terraform doesn't. App Insights stores its data in a **Log Analytics workspace**, so there are two resources:

```hcl
resource "azurerm_log_analytics_workspace" "log" {
  name                = "${var.prefix}-log"
  location            = var.location
  resource_group_name = azurerm_resource_group.rg.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
}

resource "azurerm_application_insights" "ai" {
  name                = "${var.prefix}-ai"
  location            = var.location
  resource_group_name = azurerm_resource_group.rg.name
  application_type    = "web"
  workspace_id        = azurerm_log_analytics_workspace.log.id
}
```

The Function App connects to it through `application_insights_connection_string` in `site_config` (shown in the block above).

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

### Copy the code

Copy `function_app.py`, `host.json` and `requirements.txt` from the portal lab. The function reads `FILES_ACCOUNT_URL` and `FILES_CONTAINER` from the app settings Terraform set, and `DefaultAzureCredential` picks the identity using `AZURE_CLIENT_ID`.

The portal lab's GitHub workflow logs in with secrets the portal's Deployment Center created for *that* app, so it won't work here. Setting up pipeline sign-in properly (OIDC) is the next lab. For now, deploy from your machine with **Azure Functions Core Tools** (`func --version` to check it's installed).

### Keep Terraform out of the package

<details>
<summary><strong>Stop and predict:</strong> <code>func publish</code> zips up the folder it runs in. What's in this folder that shouldn't end up inside the Function App?</summary>

Your Terraform files, and above all **`terraform.tfstate`**, which holds every resource's details in plain text, including secrets. Also the `.terraform/` folder: hundreds of MB of provider download.

</details>

Create `.funcignore` (same idea as `.gitignore`, but for the deployment package):

```
.git*
.terraform/
.python_packages/
*.tf
*.tfstate*
images
README.md
LICENSE
```

Write folder names with a trailing `/`. Without `.terraform/` the upload here was **53 MB**; with it, **8 KB**.

### Publish

Check you're signed in to the right subscription (`az account show`), then:

```
func azure functionapp publish azlab-06-func --python
```

`--python` is needed because Core Tools normally reads the language from `local.settings.json`, which is gitignored. Open the app's address (the `function_hostname` output) in a browser to check the host is up:

![Your Functions 4.0 app is up and running](images/07-host-running.png)

### Put a test file in private storage

Getting a file into the `files` container from your laptop hits **two** obstacles:

1. **Network:** public access is disabled, so the blob endpoint refuses your laptop.
2. **Permission:** shared keys are off, so the upload must use your Entra sign-in, and your account has no **data** role. Subscription Owner is control plane.

<details>
<summary><strong>Stop and predict:</strong> can Terraform create the <code>files</code> container itself, with public access disabled?</summary>

Yes. `azurerm_storage_container` takes `storage_account_id`, so Terraform creates it through **Azure Resource Manager** (`management.azure.com`, the control plane). The storage firewall only guards the **data plane**: the blob endpoint that reads and writes files.

</details>

```hcl
resource "azurerm_storage_container" "sa" {
  name               = "files"
  storage_account_id = azurerm_storage_account.sa.id
}
```

For permission, Terraform can look up **who is running it** with a **data source**. A data source reads something that already exists instead of creating it, and is referenced with `data.`:

```hcl
data "azurerm_client_config" "me" {}

resource "azurerm_role_assignment" "me" {
  role_definition_name = "Storage Blob Data Contributor"
  scope                = azurerm_storage_account.sa.id
  principal_id         = data.azurerm_client_config.me.object_id
}
```

For the network, set `public_network_access = "Enabled"` on the `sa` account **temporarily** and apply. Then upload with your sign-in (wait a few minutes if the new role isn't active yet):

```powershell
"hello from azlab-06" | Out-File test.txt
az storage blob upload --account-name azlab06storage --container-name files --name test.txt --file test.txt --auth-mode login
```

Set `public_network_access` back to `"Disabled"` and apply.

### Test over the private endpoint

Get the function key. Don't paste it anywhere shared, and renew it if you do:

```
az functionapp function keys list -n azlab-06-func -g azlab-06-terraform --function-name get_download_link
```

```powershell
curl.exe "https://azlab-06-func.azurewebsites.net/api/get-download-link?file=test.txt&code=<key>"
```

<details>
<summary><strong>Stop and predict:</strong> with public access disabled, (1) does the function still return a link? (2) Does the link download the file on your laptop?</summary>

1. **Yes.** To sign the link, the function asks storage for a user delegation key. The request leaves through the func subnet, private DNS resolves the storage name to the private endpoint, and the identity's Delegator role lets it through.
2. **No.** The link points at the public blob endpoint and your laptop is on the internet, so you get `AuthorizationFailure`: the network block. A bad signature would say `AuthenticationFailed` instead. The link is valid, but only from inside the network.

</details>

Both came true: the function returned a link, and opening it from the laptop gave `AuthorizationFailure`. The whole of the portal lab, rebuilt in code.

---

## 8. Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| `Reference to undeclared resource` | Missing nickname, e.g. `azurerm_storage_account.id` | Use `type.nickname.attribute` |
| `Unsupported block type` | Block name misspelled (e.g. `indentity`) | Check the spelling |
| Plan uses old names after editing | File not saved | Save, then plan again |
| `func publish`: *app appears to be unhealthy*; keys `BadRequest`; address times out | Host can't sign in to its storage | See [the host storage bug](#the-host-storage-bug) |
| `Key based authentication is not permitted on this storage account` | Shared keys off on the deploy storage | `shared_access_key_enabled = true` on the deploy account (check it's the right block) |
| Upload is tens of MB | `.terraform/` packed into the zip | Add `.terraform/` to `.funcignore` |
| `Can't determine project language from files` | No `local.settings.json` | Add `--python` |
| SAS link gives `InvalidUri` | Double slash after `windows.net` | `trimsuffix(..., "/")` on the account URL |
| App Insights shows nothing at all | Host dies before logging starts | Check host storage first |
| Plan wants to replace a resource you only renamed | Nickname changed | Add a `moved` block |
| `Blocks of type "delegation" are not expected here` | Delegation block put in the Function App | Move it into the func subnet |
| Setting holds text like `azurerm_storage_account.sa...` | Reference wrapped in quotes | Remove the quotes |
| `expected public_network_access to be one of ["Enabled" "Disabled"]` | Wrong capitalisation | Use `"Enabled"` or `"Disabled"` exactly |

## Check yourself

**1.** A Terraform config creates a user-assigned managed identity and grants it Storage Blob Data Reader on a storage account. Which attribute of `azurerm_user_assigned_identity` should `principal_id` in the role assignment use?

- A. `id`
- B. `client_id`
- C. `principal_id`
- D. `tenant_id`

<details><summary>Answer</summary>

**C.** Entra grants roles to the identity's **object ID**, which Terraform calls `principal_id`. `id` is the Azure resource ID (used to attach the identity to an app), and `client_id` is what code passes to pick the identity (`AZURE_CLIENT_ID`).

</details>

**2.** You rename a resource's local name from `azurerm_storage_account.func` to `azurerm_storage_account.blob`. `terraform plan` now shows the account being destroyed and recreated. What's the least disruptive fix?

- A. Run `terraform apply -refresh-only`
- B. Add a `moved` block from the old address to the new one
- C. Delete the resource from state with `terraform state rm`
- D. Change the storage account's `name` argument back

<details><summary>Answer</summary>

**B.** State knows the account by its old address. A `moved` block tells Terraform it's the same object under a new address, so the plan shows a move, not a replace. `state rm` would make Terraform forget the account and try to create a duplicate.

</details>

**3.** A storage account has `public_network_access` disabled. From a laptop on the internet, which of these still succeeds?

- A. Uploading a blob with `az storage blob upload --auth-mode login`
- B. Creating a container with `azurerm_storage_container` using `storage_account_id`
- C. Downloading a blob with a valid SAS URL
- D. Listing blobs in the Azure portal's Storage browser

<details><summary>Answer</summary>

**B.** Creating a container this way goes through Azure Resource Manager, the **control plane**. The storage firewall only guards the **data plane** (the blob endpoint), which A, C and D all use.

</details>

**4.** A Flex Consumption function app in a VNet-integrated subnet returns a SAS link for a blob in a storage account with public access disabled. A user opens the link from home and gets `AuthorizationFailure`. What does this tell you?

- A. The SAS signature is invalid
- B. The user delegation key has expired
- C. The storage firewall blocked the request's network source
- D. The function's identity lacks Storage Blob Delegator

<details><summary>Answer</summary>

**C.** `AuthorizationFailure` is the network block: the request came from outside the allowed networks. A bad or expired signature gives `AuthenticationFailed`. D is impossible here, because without the Delegator role the function couldn't have signed the link at all.

</details>

**5.** You deploy a Python function with Core Tools from your Terraform project folder. Which file stops `terraform.tfstate` being uploaded inside the deployment package?

- A. `.gitignore`
- B. `.funcignore`
- C. `host.json`
- D. `.terraformignore`

<details><summary>Answer</summary>

**B.** Core Tools reads `.funcignore` to decide what goes in the package. `.gitignore` only affects Git, so state that never reaches GitHub could still end up inside your Function App.

</details>

## 9. Clean-up

Everything in this lab is in Terraform state, so one command removes it all:

```
terraform destroy
```

Check the plan lists every resource, then type `yes`. Private endpoints and the Function App take a few minutes.

Then tidy up locally:

- Delete `test.txt` if it's still in the folder.
- If a function key was ever pasted anywhere, it's gone with the app, so there's nothing left to renew.
- Keep `terraform.tfstate` and `.terraform/` out of Git. The `.gitignore` already does this; check `git status` before you commit.

To rebuild, `terraform apply` brings everything back. You'll need to publish the code again and re-upload the test file.

---

**Next:** move state into an Azure storage account and deploy from a GitHub Actions pipeline signed in with OIDC, with no secrets stored in GitHub.

---

### Licence

[MIT](LICENSE)
