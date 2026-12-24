<div id='markdownContainer' style='width: 100%; max-width: 60rem; margin: 2rem 0;'> 
    <div style="position: relative;width: 100%;margin-bottom: 10px;">
        <img class='placeholder' src="https://hclcr.io/files/sofy/catalog/hcl-devops/generic/ProductHeroImg.png" style='width: 100%; max-width:100%!important;border-radius:5px;'>
        <div style='position:absolute;bottom:2rem;right:2rem;font-size:2.2rem;font-size: min(2rem,1.8vw);font-weight:100;color:white;width:50%;min-width:150px;'>
            Consolidate testing assets in a single browser-based platform
        </div>
    </div>
    <!-- Overview section -->
    <h1 style='font-size: 2rem!important;'>HCL DevOps Test Hub</h1>
    <div style="width: 100px; border-top: 6px solid rgba(0, 142, 148, 0.7); position: relative; top:-10px;margin-bottom:10px;"></div>
    <p>
        <span style="font-weight:700;"><span style='color:#008E94;'>HCL DevOps Test Hub</span> brings together test data</span>, test environments, test runs, and reports into a single, web-based browser interface for both testers and non-testers. HCL DevOps Test Hub provides the following capabilities:
    </p>
    <!-- Features section -->
    <h1 style='font-size: 2rem!important;margin-top:3rem;'>Features</h1>
    <div style="width: 100px; border-top: 6px solid rgba(0, 142, 148, 0.7); position: relative; top:-10px;margin-bottom:10px;"></div>
    <div style='display:grid; grid-template-columns: repeat(auto-fit, minmax(min(24rem,100%), 1fr)); grid-column-gap: 2rem; grid-row-gap: 0;'>
        <div>
            <h2>Focal point</h2>
            <div style='width:35%;float:left;margin-right:10px;'>
                <img src='https://hclcr.io/files/sofy/catalog/hcl-devops/generic/FocalPoint.png' style='float:left;width:100%;margin:5px 10px 5px 0;'>
            </div>
            <div style='width: calc(65% - 10px);float: right;'>
                <p>
                    HCL DevOps Test Hub enables test teams to bring together testing from each of the HCL DevOps Test Workbench products under a single view. Test teams working to deliver functional, integration, and performance tests benefit from a holistic view of test progress.
                </p>
            </div>
        </div>
        <div>
            <h2>Role-based access & security</h2>
            <div style='width:35%;float:right;margin-left:10px;'>
                <img src='https://hclcr.io/files/sofy/catalog/hcl-devops/generic/Security.png' style='float:left;width:100%;margin:5px 10px 5px 0;'>
            </div>
            <div style='width: calc(65% - 10px);float: right;'>
                <p>
                    Security is a key concern for our clients and therefore, HCL DevOps Test Hub brings a comprehensive, role-based access control scheme to the server with project owners assigning specific member's key permissions (by using roles), for example managing test data or working with secrets such as passwords.
                </p>
            </div>
        </div>
        <div>
            <h2>Run containerized tests from the server</h2>
            <div style='width:35%;float:left;margin-right:10px;'>
                <img src='https://hclcr.io/files/sofy/catalog/hcl-devops/generic/Testing.png' style='float:left;width:100%;margin:5px 10px 5px 0;'>
            </div>
            <div style='width: calc(65% - 10px);float: right;'>
                <p>
                    Server-based running of tests is the starting point for HCL DevOps Test Hub. For members of a project with the appropriate role, HCL DevOps Test Hub enables direct running of tests from the browser by using containers.
                </p>
            </div>
        </div>
        <div>
            <h2>Connect existing performance agents</h2>
            <div style='width:35%;float:right;margin-left:10px;'>
                <img src='https://hclcr.io/files/sofy/catalog/hcl-devops/generic/Connect.png' style='float:left;width:100%;margin:5px 10px 5px 0;'>
            </div>
            <div style='width: calc(65% - 10px);float: right;'>
                <p>
                    Agent owners can connect existing performance agents to the server and add them to a project for running schedules and Accelerated Functional Testing (AFT) Suites on the current infrastructure.
                </p>
            </div>
        </div>
        <div>
            <h2>Project overview statistics at your fingertips</h2>
            <div style='width:35%;float:left;margin-right:10px;'>
                <img src='https://hclcr.io/files/sofy/catalog/hcl-devops/generic/Statistics.png' style='float:left;width:100%;margin:5px 10px 5px 0;'>
            </div>
            <div style='width: calc(65% - 10px);float: right;'>
                <p>
                    The Overview page for HCL DevOps Test Hub offers you a quick, simple view on the state of testing for your projects.
                </p>
            </div>
        </div>
        <div>
            <h2>Reporting and Resource Monitoring services</h2>
            <div style='width:35%;float:right;margin-left:10px;'>
                <img src='https://hclcr.io/files/sofy/catalog/hcl-devops/generic/Monitoring.png' style='float:left;width:100%;margin:5px 10px 5px 0;'>
            </div>
            <div style='width: calc(65% - 10px);float: right;'>
                <p>
                    HCL DevOps Test Hub provides the home for capabilities that previously were hosted on HCL Quality Server. Reporting and the Resource Monitoring Service are in HCL DevOps Test Hub and provide a more direct relationship with their related projects. These capabilities also benefit from the project level, role-based access controls.
                </p>
            </div>
        </div>
    </div>  
    <!-- Technical details section -->
    <h1 style='font-size: 2rem!important;margin-top:3rem;'>Technical Details</h1>
    <div style="width: 100px; border-top: 6px solid rgba(0, 142, 148, 0.7); position: relative; top:-10px;margin-bottom:10px;"></div>

## **Using HCL DevOps Test Hub in SoFy**

When you are ready to use the solution in production you MUST install it with the following values set:

| Parameter                                      | Description | Default |
|------------------------------------------------|-------------|---------|
| `global.persistence.rwxStorageClass`           | For environments that do not provide a default StorageClass that supports the ReadWriteMany (RWX) accessMode, this value must be set to a suitable StorageClass that supports ReadWriteMany access. | REQUIRED |
| `hcl-devops.ingress.cert.selfSigned`           | If the ingress domain certificate is not signed by a globally trusted CA. | false |
| `hcl-devops.passwordSeed`                      | The seed used to generate all passwords. | REQUIRED |

See `README.md` in hcl-devops chart.

### Upgrade

See `README.md` in hcl-devops chart.

### Limitations

See `README.md` in hcl-devops chart.

### Supported Environments

This chart is supported on the following platforms:

* GKE when used with a storageClass supporting ReadWriteMany.

Refer to the Limitations section for any platform specific support exceptions.

</div>